"""No external calls. Exercise real worker branches with deterministic review responses."""
import json
from unittest import TestCase
from unittest.mock import patch
from . import core, story_editor, story_provider, read_along_story as stories
from . import test_read_along_story as fixture


def report(page=None):
    checks = dict.fromkeys(story_editor.CHECKS, True)
    if page is None:
        return {"decision": "pass", "checks": checks, "revisions": []}
    checks["continuity"] = False
    return {"decision": "revise", "checks": checks, "revisions": [
        {"page": page, "text": "小兔把叶子放在石头上。", "visualAction": "小兔放下叶子。",
         "interactionCue": "你找到叶子了吗？"}]}


class EditorTests(TestCase):
    setUp = fixture.StoryTests.setUp
    request = fixture.StoryTests.request
    create = fixture.StoryTests.create
    review = fixture.StoryTests.review

    def start(self):
        # Direct submission is fixture-only; emulate a resumed legacy pre-outline job.
        path = "/" + self.create("zh-Hans")["id"]
        with self.db:
            self.db.execute("UPDATE read_along_story SET provider='dashscope' WHERE id=?", (path[1:],))
        self.enterContext(patch.dict("os.environ", {"LEVELTALES_STORY_PROVIDER": "dashscope"}))
        return path

    def test_patch_then_recheck_before_first_image(self):
        path = self.start()
        engine = story_provider.MockStoryProvider()
        with patch.object(engine, "editor_review", create=True, side_effect=[report(2), report()]) as editor:
            stories.worker(self.db, engine)
            self.assertEqual(editor.call_count, 2)
            self.assertTrue(editor.call_args.args[0]["locked"])
        status = self.request("GET", path)
        self.assertEqual(status["state"], "review_text")
        self.assertEqual(status["art"], [])
        self.assertEqual(status["brief"]["editorReview"], {"mode": "ai", "revisedPages": [2]})
        self.assertEqual(status["pages"][1], "小兔把叶子放在石头上。")
        self.assertEqual(status["brief"]["visualActions"][1], "小兔放下叶子。")
        self.assertEqual(status["interactionCues"][1], "你找到叶子了吗？")
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM story_cost WHERE stage='editing'").fetchone()[0], 2)

    def test_second_review_blocks_before_art(self):
        path = self.start()
        engine = story_provider.MockStoryProvider()
        with patch.object(engine, "editor_review", create=True, side_effect=[report(2), report(3)]):
            stories.worker(self.db, engine)
        status = self.request("GET", path)
        self.assertEqual((status["state"], status["error"], status["art"]), ("failed", "editor_review_failed", []))
        self.assertFalse(stories.worker(self.db, engine))

    def test_unsafe_revision_never_reaches_model_again(self):
        path = self.start()
        engine = story_provider.MockStoryProvider()
        response = report(1)
        response["revisions"][0]["text"] = "只有坏孩子才会哭。"
        with patch.object(engine, "editor_review", create=True, return_value=response) as editor:
            stories.worker(self.db, engine)
            editor.assert_called_once()
        self.assertEqual(self.request("GET", path)["error"], "content_safety_rejected")

    def test_budget_before_editor(self):
        path = self.start()
        engine = story_provider.MockStoryProvider()
        with patch.object(engine, "editor_review", create=True) as editor, patch.dict("os.environ", {
                "LEVELTALES_BOOK_BUDGET_MICROS": "100", "LEVELTALES_EDITING_MICROS": "101"}):
            stories.worker(self.db, engine)
            editor.assert_not_called()
        self.assertEqual(self.request("GET", path)["error"], "art_budget")

    def test_parent_edit_is_checked_but_never_silently_replaced(self):
        path = self.start()
        engine = story_provider.MockStoryProvider()
        with patch.object(engine, "editor_review", create=True, return_value=report()):
            stories.worker(self.db, engine)
        pages = self.request("GET", path)["pages"]
        pages[0] = "一只小兔摘下一片叶子。"
        self.request("POST", path + "/edit", dict(self.review(path), pages=pages))
        self.assertNotIn("editorReview", self.request("GET", path)["brief"])
        self.request("POST", path + "/illustrate", self.review(path))
        with patch.object(engine, "editor_review", create=True, return_value=report(1)) as editor, \
             patch.object(engine, "draw") as draw:
            stories.worker(self.db, engine)
            self.assertTrue(editor.call_args.args[0]["locked"])
            draw.assert_not_called()
        status = self.request("GET", path)
        self.assertEqual(status["pages"], pages)
        self.assertEqual(status["error"], "editor_review_failed")

    def test_bad_response_rejected(self):
        engine = story_provider.MockStoryProvider()
        for response in (None, {}, {"decision": "pass"}, report(True), report(9),
                         dict(report(1), decision="pass"), dict(report(), checks={})):
            with patch.object(engine, "editor_review", create=True, return_value=response):
                with self.assertRaisesRegex(core.APIError, "editor_review_invalid"):
                    story_editor.assess(engine, {}, "title", ["测试。"], {}, False)

    def test_fixture_never_claims_ai_review(self):
        path = "/" + self.create("zh-Hans")["id"]
        stories.worker(self.db)
        self.assertEqual(self.request("GET", path)["brief"]["editorReview"]["mode"], "local")

    def test_editor_context_for_both_models(self):
        for provider in [story_provider.DashScopeStoryProvider, story_provider.GPTStoryProvider]:
            engine = provider("unused")
            raw = json.dumps({"choices": [{"message": {"content": json.dumps(report())}}]})
            with patch.object(engine, "_request", return_value=raw) as call:
                result = story_editor.assess(engine, {"language": "en", "voiceRevisionId": "PRIVATE",
                    "portraitID": "PRIVATE", "layers": ["turtle"], "outline": ["Wait."]},
                    "Leaf", ["Wait."], {"visualActions": ["A rabbit."]}, False)
                self.assertEqual(result, [])
                body = call.call_args.kwargs["body"]
                self.assertEqual(body["model"], engine.text_model)
                self.assertNotIn("PRIVATE", str(body))
                sent = json.loads(body["messages"][1]["content"])
                self.assertEqual(sent["visualActions"], ["A rabbit."])
                self.assertEqual(sent["outline"], ["Wait."])
                self.assertNotIn("layers", sent)

    def test_confirmed_outline_is_edited_before_sample_and_used_for_drawing(self):
        from . import app
        self.enterContext(patch.dict("os.environ", {"LEVELTALES_STORY_PROVIDER": "dashscope",
                                                    "LEVELTALES_MONTHLY_STORIES": "1"}))

        def plan(method, path="", body=None):
            return app.dispatch(self.db, method, "/v1/read-along/plans" + path, body or {},
                                bearer=self.parent["token"])[1]

        engine = story_provider.MockStoryProvider()
        params = dict(template="brush", portrait=1, theme="brush", language="zh-Hans",
                      pageCount=8, requestId=core.new_id())
        path = "/" + plan("POST", body=params)["id"]
        stories.plan_worker(self.db, engine)
        draft = plan("GET", path)
        self.assertEqual(draft["state"], "draft", draft.get("error"))
        job = "/" + plan("POST", path + "/confirm", {"pages": draft["pages"], "usePack": True})["storyId"]
        first = report(1)
        first["revisions"][0].update(text="桃桃紧紧抿着嘴巴。", visualAction="桃桃看着牙刷，紧抿嘴唇。",
                                     interactionCue="")
        with patch.object(engine, "editor_review", create=True, side_effect=[first, report()]) as editor, \
             patch.object(engine, "illustrate", wraps=engine.illustrate) as draw:
            stories.worker(self.db, engine)
            status = self.request("GET", job)
            self.assertEqual(status["state"], "queued_art", status.get("error"))
            draw.assert_not_called()
            self.assertEqual(editor.call_count, 2)
            self.assertEqual(editor.call_args.args[0]["outline"], draft["pages"])
            stories.worker(self.db, engine)
            status = self.request("GET", job)
            self.assertEqual(status["state"], "sample", status.get("error"))
            self.assertEqual(status["pages"][0], "桃桃紧紧抿着嘴巴。")
            self.assertIn("紧抿嘴唇", draw.call_args.args[1])
            self.assertEqual(editor.call_count, 2)

    def test_editor_instruction_enforces_grounded_metaphors_and_suspense_punctuation(self):
        prompt = story_editor.INSTRUCTION
        self.assertIn("Every metaphor", prompt)
        self.assertIn("cryptic riddles", prompt)
        self.assertIn("打鼓的在我这儿", prompt)
        self.assertIn("single-read clarity", prompt)
        self.assertIn("……", prompt)
        self.assertIn("...", prompt)

    def test_editor_hard_rejects_english_and_chinese_pain_promises_and_screen_directions(self):
        engine = story_provider.MockStoryProvider()
        bad_pages = (
            "打针保证不疼哦。",
            "屏幕前的小朋友快拍手！",
            "The nurse smiled and said it won't hurt at all.",
            "Dad said, \"I promise it won't hurt.\"",
            "This shot doesn't hurt at all.",
            "Hey kids watching, wave your hands!",
            "Little viewer, can you find Bear?",
        )
        for bad in bad_pages:
            with self.subTest(bad=bad):
                with patch.object(engine, "editor_review", create=True, return_value=report()):
                    with self.assertRaisesRegex(core.APIError, "editor_review_failed"):
                        story_editor.assess(engine, {"language": "en"}, "Test", [bad], {}, False)

        safe_pages = (
            "Dad said the shot might sting a little, and crying is okay.",
            "爸爸没有骗说打针不疼，轻轻握着桃桃的手。",
        )
        for safe in safe_pages:
            with self.subTest(safe=safe):
                with patch.object(engine, "editor_review", create=True, return_value=report()):
                    self.assertEqual(
                        story_editor.assess(engine, {"language": "en"}, "Test", [safe], {}, False),
                        [],
                    )


class PreschoolReviewTests(TestCase):
    def test_every_editorial_gate_is_required(self):
        for key in ("speakerClarity", "pageTransitions", "sceneEvidence", "naturalCues"):
            with self.subTest(key=key):
                self.assertIn(key + ":", story_editor.INSTRUCTION)
                engine = story_provider.MockStoryProvider()
                result = report()
                result["checks"][key] = False
                with patch.object(engine, "editor_review", create=True, return_value=result):
                    with self.assertRaises(core.APIError):
                        story_editor.assess(engine, {}, "书", ["小熊走了。"], {}, False)
                    del result["checks"][key]
                    with self.assertRaises(core.APIError):
                        story_editor.assess(engine, {}, "书", ["小熊走了。"], {}, False)

    def test_repeated_prompts_and_ambiguous_counts_block_even_after_pass(self):
        engine = story_provider.MockStoryProvider()
        with patch.object(engine, "editor_review", create=True, return_value=report()):
            for line, cues in [("妈妈数：“二——”", ["", ""]), ("小熊走了。", ["找找看。", "找找看。"])]:
                with self.assertRaises(core.APIError):
                    story_editor.assess(engine, {}, "书", [line, "再见。"], {"interactionCues": cues}, True)

    def test_visual_inspection_has_the_right_page_prompt(self):
        from . import family_story
        brief = {"template": "brush", "portrait": 1, "interactionCues": ["", "谁举手了？"]}
        pages = ["说好啦。", "桃桃一举手，爸爸就停了。"]
        self.assertNotIn("interactionCue", json.loads(family_story.scene(brief, 1, pages)))
        scene = json.loads(family_story.scene(brief, 2, pages, visual_action="桃桃举起手。"))
        self.assertEqual(scene["storyText"], pages[1])
        self.assertEqual(scene["interactionCue"], "谁举手了？")
