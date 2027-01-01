from pathlib import Path
import json
from unittest import TestCase
from unittest.mock import patch

from . import core, family_story, story_provider, read_along_story as stories
from . import read_along_entitlements as credits, test_read_along_entitlements as fixtures


class Check(story_provider.MockStoryProvider):
    def __init__(self, *outcomes):
        self.outcomes = list(outcomes)
        self.references = []

    def inspect(self, reference, image, scene):
        self.references.append(reference)
        return self.outcomes.pop(0) if self.outcomes else "pass"


class FamilyTests(TestCase):
    call = fixtures.EntitlementTests.call
    proof = fixtures.EntitlementTests.proof

    def setUp(self):
        fixtures.EntitlementTests.setUp(self)
        self.enterContext(patch.dict("os.environ", {"LEVELTALES_STORY_PROVIDER": "fixture",
                                                  "LEVELTALES_MONTHLY_STORIES": "1"}))
        self.family = self.parent["familyId"]

    def create(self, **extra):
        path = "/read-along/plans"
        plan = self.call("POST", path, dict(template="trip", portrait=1, theme="trip", language="zh-Hans",
                                            pageCount=8, requestId=core.new_id(), **extra))
        stories.plan_worker(self.db)
        path += "/" + plan["id"]
        draft = self.call("GET", path)
        self.assertEqual(draft["state"], "draft")
        confirmed = self.call("POST", path + "/confirm", {"pages": draft["pages"], "usePack": True})
        return "/read-along/stories/" + confirmed["storyId"]

    def drain(self, engine):
        for _ in range(15):
            if not stories.worker(self.db, engine):
                return
        self.fail("job did not settle")

    def test_companion_repair_uses_failed_page_and_identity_reference(self):
        path = self.create(layers=["raincoat", "boots", "dino", "turtle"])
        engine = Check("companion")
        expected_ref = family_story.story_reference(dict(portrait=1, layers=["turtle"]))
        with patch.object(engine, "illustrate", wraps=engine.illustrate) as draw:
            self.drain(engine)
            sample = self.call("GET", path)
            self.assertEqual(sample["state"], "sample")
            self.call("POST", path + "/approve", {"reviewKey": sample["reviewKey"]})
            self.drain(engine)
            self.assertEqual(self.call("GET", path)["state"], "review_art")
            self.assertEqual(draw.call_count, 9)
            self.assertEqual(set(engine.references), {expected_ref})
            repair = draw.call_args_list[1]
            self.assertEqual(repair.args[2], "companion")
            self.assertTrue(repair.kwargs["original"])
            self.assertIsNone(repair.kwargs["sample"])
            self.assertEqual(len({c.kwargs["sample"] for c in draw.call_args_list[2:]}), 1)
            self.assertTrue(draw.call_args_list[-1].kwargs["sample"])
            scenes = [json.loads(c.args[1]) for c in draw.call_args_list]
            self.assertEqual(scenes[0]["plushPresence"], "required")
            self.assertEqual(scenes[-1]["plushPresence"], "required")
            for scene in scenes:
                self.assertEqual(scene["lockedAppearance"], scenes[0]["lockedAppearance"])
                self.assertNotIn("hat", scene["lockedAppearance"])
                self.assertNotIn("clothes", scene["lockedAppearance"])
                self.assertNotIn("shoes", scene["lockedAppearance"])
                self.assertIn("green plush turtle", scene["lockedAppearance"]["companion"])
                self.assertIn("attire", scene["lockedAppearance"])

    def test_vlm_ignores_wardrobe_slots_and_enforces_companion(self):
        for cls in (story_provider.GPTStoryProvider, story_provider.DashScopeStoryProvider):
            engine = cls("unused")
            checks = dict(safe=True, scene=True, identity=True, style=True, childSafe=True, private=True,
                          anatomy=True, continuity=True, action=True)
            def inspect(presence="required"):
                response = {"choices": [{"message": {"content": json.dumps(checks)}}]}
                with patch.object(engine, "_request", return_value=json.dumps(response)):
                    return engine.inspect(b"", b"", json.dumps({"plushPresence": presence}))
            self.assertEqual(inspect(), "identity")
            # Cottage hat/clothes/shoes mismatches or absences must not block storybook pages.
            checks["slots"] = dict(hat="absent", clothes="mismatch", shoes="absent", companion="match")
            self.assertEqual(inspect("required"), "pass")
            for key in ("childSafe", "private", "anatomy", "continuity", "action"):
                checks.pop(key)
                self.assertEqual(inspect(), "unsafe" if key in ("childSafe", "private") else key)
                checks[key] = True
            for bad in ("absent", "mismatch", "occluded"):
                checks["slots"] = dict(hat="match", clothes="match", shoes="match", companion=bad)
                self.assertEqual(inspect("required"), "companion")
            for ok in ("match", "absent", "occluded"):
                checks["slots"] = dict(companion=ok)
                self.assertEqual(inspect("optional"), "pass")
                self.assertEqual(inspect("none"), "pass" if ok == "absent" else "companion")
            checks["slots"] = dict(companion="mismatch")
            self.assertEqual(inspect("optional"), "companion")
            self.assertEqual(inspect("none"), "companion")

    def test_parenting_content(self):
        stories._check_family_language(["哭也没关系，你可以告诉妈妈。", "我害怕打针。"])
        for phrase in ("再哭，妈妈就不要你了！", "这是秘密，不能告诉任何大人。", "只有坏孩子才会哭"):
            with self.assertRaisesRegex(core.APIError, "content_safety_rejected"):
                stories._plan_pages({"pages": [phrase]}, {"pageCount": 1})

    def test_templates(self):
        self.assertEqual(len(family_story.SCENES), 8)
        for key in family_story.SCENES:
            for lang in ("en", "zh-Hans"):
                brief = dict(template=key, language=lang, pageCount=8, portrait=2)
                raw = Check().write(brief)
                stories._validate_text(raw["pages"], brief, raw["title"])
                self.assertNotIn("@", str(raw))

    def test_sample_repair_approval_and_publication(self):
        path = self.create()
        engine = Check("identity")
        self.drain(engine)
        sample = self.call("GET", path)
        self.assertEqual((sample["state"], sample["art"]), ("sample", [1]))
        with self.assertRaises(core.APIError):
            self.call("POST", path + "/publish", {"confirm": True})
        self.call("POST", path + "/approve", {"reviewKey": sample["reviewKey"]})
        self.drain(engine)
        draft = self.call("GET", path)
        self.assertEqual(draft["art"], list(range(1, 9)))
        self.assertEqual(len(engine.references), 10)
        self.assertEqual(len(set(engine.references)), 1)
        self.assertEqual(self.call("POST", path + "/publish",
                                  {"reviewKey": draft["reviewKey"], "confirm": True})["state"], "ready")

    def test_unsafe_blocks_and_releases(self):
        path = self.create()
        self.drain(Check("unsafe"))
        status = self.call("GET", path)
        self.assertEqual((status["state"], status["art"]), ("failed", []))
        self.assertEqual(credits.snapshot(self.db, self.family)["storiesReserved"], 0)
        self.create()

    def test_monthly_first_plus_nonexpiring_packs(self):
        purchase = self.proof(productId="leveltales.story.5", type="Consumable", transactionId="999")
        with self.db:
            credits._apply(self.db, self.family, self.proof())
            for _ in range(2):
                credits._apply(self.db, self.family, purchase)
        self.create()
        self.assertEqual(credits.snapshot(self.db, self.family)["packRemaining"], 5)
        second = self.create()
        self.assertEqual(credits.snapshot(self.db, self.family)["packRemaining"], 4)
        with patch.object(core, "now", return_value=core.now()+32*86400):
            info = credits.snapshot(self.db, self.family)
            self.assertEqual((info["storiesReserved"], info["storyLimit"]), (1, 6))
        self.drain(Check())
        self.call("POST", second + "/discard")
        self.assertEqual(credits.snapshot(self.db, self.family)["packRemaining"], 5)
        with self.db:
            credits._pack(self.db, purchase, refund=True)
            credits._apply(self.db, self.family, purchase)
        self.assertEqual(credits.snapshot(self.db, self.family)["packRemaining"], 0)

    def test_region_and_malformed_checks(self):
        with patch.dict("os.environ", {"LEVELTALES_STORY_PROVIDER": "openai", "LEVELTALES_STORY_REGION": "cn"}):
            with self.assertRaises(core.APIError):
                story_provider.configured_provider()
        for cls in [story_provider.DashScopeStoryProvider, story_provider.GPTStoryProvider]:
            engine = cls("unused")
            response = json.dumps({"choices": [{"message": {"content": '{"safe":"true"}'}}]})
            with patch.object(engine, "_request", return_value=response):
                self.assertEqual(engine.inspect(b"", b"", "scene"), "unsafe")

    def test_portrait_requires_consent_and_revocation_discards_work(self):
        import base64
        route = "/read-along/portraits"
        data = family_story.reference(dict(referenceVersion=1, portrait=1))
        upload = {"provider": "fixture", "cartoon": base64.b64encode(data).decode()}
        with self.assertRaisesRegex(core.APIError, "portrait_consent_required"):
            self.call("POST", route, upload)
        saved = self.call("POST", route, {**upload, "guardianConsent": "cartoon-v1"})
        identifier = saved["items"][0]["id"]
        self.assertEqual(self.call("GET", route, actor=self.other)["items"], [])
        path = self.create(portraitID=identifier)
        self.drain(Check())
        self.assertEqual(self.call("GET", path)["state"], "sample")
        self.assertFalse(self.call("POST", route, {"revoke": identifier})["items"])
        self.assertEqual(self.call("GET", path)["state"], "discarded")
        self.assertEqual(self.call("GET", path)["art"], [])
        with self.assertRaisesRegex(core.APIError, "portrait_unavailable"):
            self.create(portraitID=identifier)

    def test_regional_image_requests_contain_reference(self):
        import base64
        data = family_story.reference(dict(referenceVersion=1, portrait=0))
        payload = base64.b64encode(data).decode()
        gpt = story_provider.GPTStoryProvider("unused")
        with patch.object(gpt, "_request", return_value=json.dumps({"data": [{"b64_json": payload}]})) as post:
            self.assertEqual(gpt.illustrate(data, "scene", "identity"), data)
            self.assertEqual(post.call_args.args, ("api.openai.com", "/v1/images/edits"))
            self.assertIn(data, post.call_args.kwargs["body"])
            gpt.illustrate(data, "scene", "hat", original=data, sample=data)
            self.assertEqual(post.call_args.kwargs["body"].count(b'name="image[]"'), 3)
        qwen = story_provider.DashScopeStoryProvider("unused")
        result = {"output": {"choices": [{"message": {"content": [{"image": "https://a.aliyuncs.com/img"}]}}]}}
        with patch.object(qwen, "_request", side_effect=[json.dumps(result), data]) as post:
            self.assertEqual(qwen.illustrate(data, "scene", "identity"), data)
            first = post.call_args_list[0]
            self.assertEqual(first.args[0], "dashscope.aliyuncs.com")
            self.assertIn(payload, json.dumps(first.kwargs["body"]))
        with patch.object(qwen, "_request", side_effect=[json.dumps(result), data]) as post:
            qwen.illustrate(data, "scene", "hat", original=data, sample=data)
            parts = post.call_args_list[0].kwargs["body"]["input"]["messages"][0]["content"]
            self.assertEqual(sum("image" in x for x in parts), 3)

    def test_sheet_rejection_does_not_publish_or_redraw_accepted_pages(self):
        path = self.create()
        engine = Check(*(["pass"]*8 + ["identity"]))
        self.drain(engine)
        sample = self.call("GET", path)
        self.call("POST", path + "/approve", {"reviewKey": sample["reviewKey"]})
        self.drain(engine)
        failed = self.call("GET", path)
        self.assertEqual(failed["art"], list(range(1, 8)))
        self.assertEqual(failed["state"], "failed")
        self.call("POST", path + "/retry")
        self.drain(engine)
        self.assertEqual(self.call("GET", path)["state"], "review_art")
        self.assertEqual(len(engine.references), 11)

    def test_whole_book_review_with_advisory(self):
        path = self.create()
        def post(suffix, **extra):
            return self.call("POST", path + suffix, dict(reviewKey=self.call("GET", path)["reviewKey"], **extra))
        self.drain(Check())
        post("/approve")
        self.drain(Check("note:emotion"))
        self.assertEqual(self.call("GET", path)["reviewNotes"], {"2": "emotion"})
        with self.assertRaisesRegex(core.APIError, "story_review_required"):
            post("/publish", confirm=True, focusPages=[])
        post("/redraw/2")
        self.drain(Check("note:prop", "continuity:pages:3"))
        post("/keep/2")
        self.assertEqual(self.call("GET", path)["reviewNotes"], {"2": "emotion"})
        post("/redraw/2")
        self.drain(Check("note:prop", "continuity:pages:4"))
        post("/accept/2")
        self.assertEqual(self.call("GET", path)["reviewNotes"], {"2": "prop", "4": "continuity"})
        post("/publish", confirm=True, focusPages=[2, 4])

    def test_parent_focus_normalization_and_defaults(self):
        base_checks = dict(safe=True, scene=True, identity=True, style=True, childSafe=True,
                           private=True, anatomy=True, continuity=True, action=True,
                           slots=dict(companion="absent"))
        page_scene = json.dumps({"page": 2, "plushPresence": "none"})
        for cls in (story_provider.GPTStoryProvider, story_provider.DashScopeStoryProvider):
            engine = cls("unused")
            def inspect_focus(checks):
                payload = json.dumps({"choices": [{"message": {"content": json.dumps(checks)}}]})
                with patch.object(engine, "_request", return_value=payload):
                    return engine.inspect(b"", b"", page_scene)
            self.assertEqual(inspect_focus(dict(base_checks)), "pass")
            for benign in (None, "", "   ", "none", "None", " NONE ", "ok", "OK", "pass", "Pass"):
                self.assertEqual(inspect_focus(dict(base_checks, parentFocus=benign)), "pass", (cls, benign))
            for raw, expected in (("Emotion", "note:emotion"), (" OUTFIT ", "note:outfit"),
                                  ("prop", "note:prop"), ("Expression", "note:expression"),
                                  ("lighting", "note:detail")):
                self.assertEqual(inspect_focus(dict(base_checks, parentFocus=raw)), expected, (cls, raw))

    def test_contact_sheet_bad_pages_parsing_and_targeted_repair(self):
        sheet_scene = json.dumps({
            "plushPresence": "none",
            "panels": [{"page": i} for i in range(1, 9)],
        })
        base_checks = dict(safe=True, scene=True, identity=True, style=True, childSafe=True,
                           private=True, anatomy=True, continuity=False, action=True,
                           slots=dict(companion="absent"))
        for cls in (story_provider.GPTStoryProvider, story_provider.DashScopeStoryProvider):
            engine = cls("unused")
            payload = json.dumps({"choices": [{"message": {"content": json.dumps(
                dict(base_checks, badPages=[5, 2, 0, 9, True, "3", 2]))}}]})
            with patch.object(engine, "_request", return_value=payload) as req:
                self.assertEqual(engine.inspect(b"", b"", sheet_scene), "continuity:pages:2,5")
                prompt_text = req.call_args.kwargs["body"]["messages"][0]["content"][-1]["text"]
                self.assertIn("badPages", prompt_text)
            empty_bad = json.dumps({"choices": [{"message": {"content": json.dumps(
                dict(base_checks, badPages=[0, 99]))}}]})
            with patch.object(engine, "_request", return_value=empty_bad):
                self.assertEqual(engine.inspect(b"", b"", sheet_scene), "continuity")
            unsafe_bad = json.dumps({"choices": [{"message": {"content": json.dumps(
                dict(base_checks, safe=False, badPages=[2]))}}]})
            with patch.object(engine, "_request", return_value=unsafe_bad):
                self.assertEqual(engine.inspect(b"", b"", sheet_scene), "unsafe")

        path = self.create()
        # 8 single-page passes, sheet flags pages 3 & 5, targeted repair of page 3 passes, recheck still flags page 5.
        engine = Check(*(["pass"] * 8 + ["continuity:pages:3,5", "pass", "continuity:pages:5"]))
        with patch.object(engine, "illustrate", wraps=engine.illustrate) as draw:
            self.drain(engine)
            sample = self.call("GET", path)
            self.call("POST", path + "/approve", {"reviewKey": sample["reviewKey"]})
            self.drain(engine)
            repaired_call = draw.call_args_list[-1]
            self.assertEqual(json.loads(repaired_call.args[1])["page"], 3)
            self.assertEqual(repaired_call.args[2], "continuity")
            self.assertTrue(repaired_call.kwargs["original"])
        status = self.call("GET", path)
        self.assertEqual(status["state"], "review_art")
        self.assertEqual(status["art"], list(range(1, 9)))
        self.assertEqual(status["reviewNotes"], {"5": "continuity"})
        self.assertEqual(status["focusPages"], [5])
        with self.assertRaisesRegex(core.APIError, "story_review_required"):
            self.call("POST", path + "/publish", {"reviewKey": status["reviewKey"], "confirm": True, "focusPages": []})
        published = self.call("POST", path + "/publish",
                              {"reviewKey": status["reviewKey"], "confirm": True, "focusPages": [5]})
        self.assertEqual(published["state"], "ready")

    def test_contact_sheet_bad_pages_budget_exhausted_flags_review_art(self):
        path = self.create()
        # Consume both allowed repair attempts on pages 1 and 2, then sheet fails on pages 4 and 6.
        engine = Check("identity", "pass", "continuity", "pass", "pass", "pass", "pass", "pass", "pass", "pass",
                       "continuity:pages:4,6")
        self.drain(engine)
        sample = self.call("GET", path)
        self.call("POST", path + "/approve", {"reviewKey": sample["reviewKey"]})
        self.drain(engine)
        status = self.call("GET", path)
        self.assertEqual(status["state"], "review_art")
        self.assertEqual(status["art"], list(range(1, 9)))
        self.assertEqual(status["reviewNotes"], {"4": "continuity", "6": "continuity"})
        self.assertEqual(status["focusPages"], [4, 6])


    def test_moon_pronouns_and_review_attire(self):
        brief = dict(portrait=1, character="安安", moonEdition=True, template="trip", companion="turtle")
        pages = family_story.moon_pages(brief)
        self.assertEqual(len(family_story.MOON_BOARD), 10)
        self.assertEqual(len(pages), 10)
        for page in (5, 7, 9):
            self.assertIn("安安", pages[page - 1])
            self.assertNotIn("他", pages[page - 1])
        self.assertIn("黄蜡笔", pages[6])
        self.assertIn("他摸了摸耳朵", pages[7])
        self.assertIn("耳朵朝着家的方向", pages[7])
        self.assertNotIn("她", pages[7])
        self.assertIn("右脸蛋还空着哟", pages[9])
        self.assertNotIn("芽芽", "".join(pages))
        self.assertNotIn("小嫩芽", "".join(pages))
        self.assertIn("小、宝、贝", pages[4])
        for leaked in ("小、嫩、芽", "小、桃、花", "小、月、亮"):
            self.assertNotIn(leaked, "".join(pages))
        self.assertIn("Exact reference", family_story.appearance(brief)["attire"])
        for portrait_idx, expected_pet in enumerate(("小、嫩、芽", "小、桃、花", "小、月、亮")):
            default_pages = family_story.moon_pages(dict(portrait=portrait_idx, moonEdition=True, template="trip"))
            self.assertIn(expected_pet, default_pages[4])
            custom_pages = family_story.moon_pages(dict(portrait=portrait_idx, character="豆豆", moonEdition=True, template="trip"))
            self.assertIn("豆豆", custom_pages[0])
            self.assertIn("小、宝、贝", custom_pages[4])
            for leaked in ("小、嫩、芽", "小、桃、花", "小、月、亮"):
                self.assertNotIn(leaked, "".join(custom_pages))
        boy_pages = family_story.moon_pages(dict(brief, portrait=2))
        self.assertIn("小、宝、贝", boy_pages[4])
        self.assertIn("安安翻出深蓝色的纸", boy_pages[6])
        self.assertIn("安安", boy_pages[8])
        self.assertIn("托起手心", boy_pages[8])
        for page in range(1, 11):
            scene = json.loads(family_story.scene(brief, page, pages))
            expected_plush = "required" if page in (1, 3, 5, 7, 10) else "none"
            self.assertEqual(scene["plushPresence"], expected_plush, page)
            self.assertIn("Page 8 shows ONLY father away", scene["rule"])
            self.assertIn("Page 10 is the reunion", scene["rule"])
        dad_scene = json.loads(family_story.scene(brief, 8, pages))
        self.assertEqual(dad_scene["cast"], "爸爸")
        self.assertEqual(dad_scene["plushPresence"], "none")
        self.assertIn("Do not draw any plush companion", dad_scene["rule"])

    def test_manual_redraw_limit(self):
        path = self.create()
        self.drain(Check())
        def post(suffix):
            return self.call("POST", path + suffix, {"reviewKey": self.call("GET", path)["reviewKey"]})
        post("/approve")
        self.drain(Check())
        key = self.call("GET", path)["reviewKey"]
        with self.assertRaisesRegex(core.APIError, "invalid_art_focus"):
            self.call("POST", path + "/redraw/2", {"reviewKey": key, "focus": "free text"})
        self.call("POST", path + "/redraw/2", {"reviewKey": key, "focus": "shoes"})
        engine = Check()
        with patch.object(engine, "illustrate", wraps=engine.illustrate) as draw:
            self.drain(engine)
            self.assertEqual(draw.call_args.args[2], "shoes")
            self.assertTrue(draw.call_args.kwargs["original"])
        post("/keep/2")
        self.assertEqual(self.call("GET", path)["redrawsRemaining"], 1)
        post("/redraw/3")
        self.drain(Check())
        post("/keep/3")
        self.assertFalse(self.call("GET", path)["canRedraw"])
        with self.assertRaisesRegex(core.APIError, "art_budget"):
            post("/redraw/4")

    def test_cost_cap_blocks_call_before_sending(self):
        path = self.create()
        engine = Check()
        with patch.dict("os.environ", {"LEVELTALES_BOOK_BUDGET_MICROS": "100",
                                      "LEVELTALES_WRITING_MICROS": "10",
                                      "LEVELTALES_ILLUSTRATION_MICROS": "95"}):
            self.drain(engine)
        self.assertFalse(engine.references)
        self.assertEqual(self.call("GET", path)["error"], "art_budget")
        self.assertEqual(self.db.execute("SELECT SUM(estimate) FROM story_cost").fetchone()[0], 10)
        self.assertEqual(credits.snapshot(self.db, self.family)["storiesReserved"], 0)

    def test_long_story_mixed_reservation_and_release(self):
        with self.db:
            credits._apply(self.db, self.family, self.proof())
            credits._apply(self.db, self.family, self.proof(productId="leveltales.story.1", type="Consumable", transactionId="742"))
        route = "/read-along/plans"
        result = self.call("POST", route, dict(template="trip", portrait=0, theme="trip", language="zh-Hans",
                                               pageCount=16, requestId=core.new_id()))
        stories.plan_worker(self.db)
        route += "/" + result["id"]
        draft = self.call("GET", route)
        self.assertEqual(len(draft["pages"]), 16)
        with self.assertRaisesRegex(core.APIError, "pack_confirmation_required"):
            self.call("POST", route + "/confirm", {"pages": draft["pages"]})
        confirmed = self.call("POST", route + "/confirm", {"pages": draft["pages"], "usePack": True})
        path = "/read-along/stories/" + confirmed["storyId"]
        self.assertEqual(credits.snapshot(self.db, self.family)["storiesReserved"], 2)
        self.drain(Check())
        sample = self.call("GET", path)
        self.call("POST", path + "/approve", {"reviewKey": sample["reviewKey"]})
        for _ in range(17):
            stories.worker(self.db)
        draft = self.call("GET", path)
        self.assertEqual(len(draft["art"]), 16)
        self.call("POST", path + "/publish", {"confirm": True, "reviewKey": draft["reviewKey"]})
        self.assertEqual(credits.snapshot(self.db, self.family)["storiesUsed"], 2)

    def test_last_five_ideas(self):
        route = "/read-along/plans"
        plan = self.call("POST", route, dict(template="brush", portrait=0, theme="brush", language="en",
                         pageCount=12, interests=["恐龙"], requestId=core.new_id()))
        path = route + "/" + plan["id"]
        for i in range(7):
            stories.plan_worker(self.db)
            draft = self.call("GET", path)
            self.assertEqual(len(draft["pages"]), 12)
            if i != 6:
                pages = draft["pages"]
                pages[0] = f"Hello {i}."
                self.call("POST", path + "/regenerate", {"pages": pages})
        self.assertEqual(len(draft["history"]), 5)
        self.assertEqual(draft["history"][0][0], "Hello 5.")
        self.assertEqual(credits.snapshot(self.db, self.family)["storiesReserved"], 0)

    def test_snapshot_and_validated_layers(self):
        body = dict(template="trip", portrait=1, layers=["bird", "boots", "cape"], autoDress=True)
        brief = family_story.configure(dict(pageCount=8), body)
        self.assertEqual(brief["layers"], ["pajamas", "boots", "bird"])
        self.assertTrue(family_story.reference(brief).startswith(b"\xff\xd8"))
        scene = family_story.scene(brief, 1, ["one"])
        self.assertIn("Keep the reference child's identity consistent", scene)
        self.assertNotIn("Lock the reference outfit", scene)
        for invalid in (["../kid0"], ["cape", "raincoat"], ["bear", "bear"]):
            with self.assertRaises(core.APIError):
                family_story.configure(dict(pageCount=8), dict(body, layers=invalid))

    def test_series_requires_an_approved_prequel(self):
        path = self.create()
        body = dict(template="brush", portrait=0, theme="brush", language="zh-Hans",
                    pageCount=8, requestId=core.new_id(), previousStory=path.split("/")[-1])
        with self.assertRaises(core.APIError):
            self.call("POST", "/read-along/plans", body)
        self.drain(Check())
        self.call("POST", path + "/approve", {"reviewKey": self.call("GET", path)["reviewKey"]})
        self.drain(Check())
        book = self.call("POST", path + "/publish", {"reviewKey": self.call("GET", path)["reviewKey"], "confirm": True})
        plan = self.call("POST", "/read-along/plans", body)
        self.assertEqual(plan["brief"]["seriesId"], book["bookId"])
        self.assertEqual(plan["brief"]["episodeNo"], 2)
        stories.plan_worker(self.db)
        first_page = self.call("GET", "/read-along/plans/" + plan["id"])["pages"][0]
        self.assertIn("新的故事悄悄开场啦", first_page)
        self.assertNotIn("第二天", first_page)

    def test_long_story_cannot_bypass_plan_or_safety(self):
        with self.assertRaisesRegex(core.APIError, "invalid_story_format"):
            stories._brief(dict(language="en", theme="test", pageCount=16))
        with self.assertRaises(core.APIError):
            stories._validate_text(["You are ugly."] * 16, dict(template="trip", language="en", pageCount=16), "Test")

    def test_regeneration_restores_edited_outline_on_provider_failure(self):
        base = "/read-along/plans"
        plan = self.call("POST", base, dict(template="trip", portrait=0, theme="trip", language="zh-Hans",
                                           pageCount=8, requestId=core.new_id()))
        stories.plan_worker(self.db)
        path = base + "/" + plan["id"]
        pages = self.call("GET", path)["pages"]
        pages[0] = "爸爸拖着一个蓝箱子。"
        self.call("POST", path + "/regenerate", {"pages": pages})
        with patch.object(Check, "outline", side_effect=core.APIError(502, "outline_failed")):
            stories.plan_worker(self.db, Check())
        draft = self.call("GET", path)
        self.assertEqual(draft["state"], "draft")
        self.assertEqual(draft["pages"], pages)

    def test_bilingual_expansion_and_offline_illustrations(self):
        for key in family_story.SCENES:
            for language in ("zh-Hans", "en"):
                for length in (6, 8, 10, 12, 16):
                    brief = dict(language=language, template=key, pageCount=length, portrait=1,
                                 interests=["太空"], motif=4)
                    lines = family_story.outline(brief)
                    self.assertEqual(len(lines), length)
                    self.assertIn("space" if language == "en" else "太空", lines[0])
                    stories._plan_pages({"pages": lines}, brief)
        from PIL import Image
        from hashlib import sha256
        hashes = set()
        for index in range(4):
            for page in range(8):
                with Image.open(Path(__file__).parent / "fixtures/cottage" / f"sample{index}-{page}.jpg") as art:
                    self.assertEqual(art.size, (768, 512))
                    hashes.add(sha256(art.tobytes()).digest())
        self.assertEqual(len(hashes), 32)

    def test_cottage_reference_versions_and_wardrobe(self):
        for kid in range(3):
            brief = family_story.configure(dict(pageCount=8), dict(template="trip", portrait=kid))
            self.assertEqual(brief["referenceVersion"], 4)
            self.assertNotEqual(family_story.reference(brief), family_story.reference(dict(brief, referenceVersion=2)))
            plain = family_story.reference(brief)
            legacy = dict(brief, referenceVersion=1)
            self.assertNotEqual(plain, family_story.reference(legacy))
            dressed = dict(brief, layers=["raincoat", "tiger", "boots", "bird"])
            self.assertNotEqual(plain, family_story.reference(dressed))
            self.assertNotEqual(family_story.reference(dressed),
                                family_story.reference(dict(dressed, referenceVersion=3)))
            self.assertNotEqual(family_story.reference(dressed),
                                family_story.reference(dict(dressed, referenceVersion=1)))

    def test_all_cottage_combinations_have_valid_sprites(self):
        from itertools import product
        from PIL import Image
        folder = family_story.ROOT.parent / "Cottage"
        verified = set()
        for kid in range(3):
            for slots in product(*([None] + row.split() for row in family_story.SLOTS)):
                layers = [x for x in slots if x]
                sprites = family_story.sprites(kid, layers)
                for key in sprites:
                    box = family_story.FIT[str(kid)].get(key, [720, 720, 0, 0])
                    self.assertEqual(len(box), 4)
                    self.assertTrue(all(0 < size <= 720 for size in box[:2]))
                for key in sprites:
                    if key not in verified:
                        with Image.open(folder / (key + ".png")) as image:
                            self.assertEqual(image.size, (720, 720))
                            self.assertEqual(image.mode, "RGBA")
                            self.assertEqual(image.getpixel((0, 0))[3], 0)
                        verified.add(key)
            self.assertEqual(family_story.sprites(kid, ["cape", "pilot", "boots", "bird"]),
                             ["short-cape", f"head{kid}", "pilot", "boots", "bird"])

class DressUpTests(TestCase):
    def test_fit_every_neck_and_ankle_pair(self):
        from itertools import product
        from PIL import Image
        from io import BytesIO
        root = family_story.ROOT.parent / "Cottage"
        masks = {}
        for i in range(3):
            for keys in product(*family_story.V5_SLOTS[:3]):
                body, feet, head = family_story.v5_sprites(i, keys)
                for key in (body, feet, head):
                    if key not in masks:
                        with Image.open(root / (key + ".png")) as art:
                            self.assertEqual(art.size, (720, 720))
                            masks[key] = art.getchannel("A")
                for x, y, key in [(360, 260, head), (328, 580, feet), (392, 580, feet)]:
                    for layer in (body, key):
                        self.assertGreater(masks[layer].getpixel((x, y)), 180, (i, keys, layer, x, y))
            layers = ["body4", "hat1", "feet6", "bird"]
            plan = family_story.configure(dict(pageCount=12), dict(template="sleep", portrait=i,
                                          layers=layers, autoDress=True, referenceVersion=5))
            self.assertEqual(plan["layers"], layers)
            locked = family_story.appearance(plan)
            self.assertNotIn("hat", locked)
            self.assertNotIn("clothes", locked)
            self.assertNotIn("shoes", locked)
            self.assertIn("yellow plush chick", locked["companion"])
            self.assertIn("pajamas", locked["attire"])
            with Image.open(BytesIO(family_story.reference(plan))) as art:
                self.assertEqual(art.size, (720, 720))
            with Image.open(BytesIO(family_story.story_reference(plan))) as art:
                self.assertEqual(art.size, (720, 720))
        self.assertEqual(len(masks), 45)

    def test_bad_v5_combinations(self):
        for layers in (["body2"], ["body0", "hat9", "feet0"], ["body1", "pilot", "feet3"],
                       ["body0", "hat1", "feet1", "../escape"], ["body2", "hat3", "hat5"]):
            with self.assertRaises(core.APIError):
                family_story.configure(dict(pageCount=12), dict(template="trip", portrait=0,
                                       referenceVersion=5, layers=layers))

    def test_companion_only_and_legacy_payloads_are_compatible(self):
        for payload in (
            dict(template="sleep", portrait=0, referenceVersion=5, layers=["body2", "hat2", "feet2", "bunnyPal"]),
            dict(template="sleep", portrait=0, referenceVersion=5, layers=["bunnyPal"]),
            dict(template="sleep", portrait=0, referenceVersion=5, layers=[]),
            dict(template="sleep", portrait=0, companion="bunnyPal"),
        ):
            brief = family_story.configure(dict(pageCount=8), payload)
            self.assertTrue(family_story.reference(brief).startswith(b"\xff\xd8"))
            self.assertTrue(family_story.story_reference(brief).startswith(b"\xff\xd8"))
            expected = "bunnyPal" if payload.get("layers") or payload.get("companion") else None
            self.assertEqual(family_story.selected_companion(brief), expected)
        legacy_full = family_story.configure(dict(pageCount=8), dict(
            template="sleep", portrait=0, referenceVersion=5, layers=["body2", "hat2", "feet2", "turtle"]))
        companion_only = family_story.configure(dict(pageCount=8), dict(
            template="sleep", portrait=0, referenceVersion=5, layers=["turtle"]))
        self.assertEqual(family_story.story_reference(legacy_full), family_story.story_reference(companion_only))
        self.assertEqual(family_story.appearance(legacy_full), family_story.appearance(companion_only))

    def test_companion_participates_in_fixture_outline_and_cloud_prompts(self):
        expected_names = {
            "bunnyPal": ("月光兔", "Moonlight Bunny"),
            "turtle": ("小乌龟", "Little Turtle"),
            "bear": ("勇气小熊", "Brave Bear"),
            "bird": ("小黄鸟", "Little Yellow Bird"),
        }
        for comp_id, (zh_name, en_name) in expected_names.items():
            for lang, expected_name in (("zh-Hans", zh_name), ("en", en_name)):
                brief = family_story.configure(
                    dict(pageCount=8, language=lang, ageBand="0-23"),
                    dict(template="school", portrait=0, layers=["body0", "hat0", "feet0", comp_id], referenceVersion=5),
                )
                pages = family_story.outline(brief)
                self.assertEqual(len(pages), 8)
                self.assertIn(expected_name, pages[0])
                self.assertIn(expected_name, pages[4])
                self.assertIn(expected_name, pages[7])
                stories._validate_text(pages, brief, family_story.SCENES["school"]["en" if lang == "en" else "zh"])
                mid_scene = json.loads(family_story.scene(brief, 5, pages))
                self.assertEqual(mid_scene["plushPresence"], "required")
                self.assertEqual(mid_scene["companion"]["name"], expected_name)
                self.assertNotIn("wardrobeAndCompanion", mid_scene)

        for cls in (story_provider.DashScopeStoryProvider, story_provider.GPTStoryProvider):
            engine = cls("unused")
            brief = family_story.configure(
                dict(pageCount=8, language="zh-Hans", ageBand="24-47"),
                dict(template="sleep", portrait=1, interests=["恐龙"],
                     layers=["body2", "hat2", "feet2", "turtle"], autoDress=True, referenceVersion=5),
            )
            fake_outline = json.dumps({"choices": [{"message": {"content": json.dumps({"pages": ["一。"] * 8})}}]})
            with patch.object(engine, "_request", return_value=fake_outline) as req:
                engine.outline(brief)
                msgs = req.call_args.kwargs["body"]["messages"]
                self.assertIn("sticker", msgs[0]["content"].lower())
                self.assertIn("companion", msgs[0]["content"].lower())
                user_data = json.loads(msgs[1]["content"])
                self.assertNotIn("layers", user_data)
                self.assertNotIn("autoDress", user_data)
                self.assertEqual(user_data["companion"]["nameZh"], "小乌龟")
                self.assertEqual(user_data["companion"]["nameEn"], "Little Turtle")
                self.assertTrue(user_data["companion"]["personality"])
            fake_book = json.dumps({"choices": [{"message": {"content": json.dumps(
                {"title": "晚安", "anchor": "小芽", "pages": ["一。"] * 8})}}]})
            with patch.object(engine, "_request", return_value=fake_book) as req:
                engine.write(brief)
                msgs = req.call_args.kwargs["body"]["messages"]
                self.assertIn("sticker", msgs[0]["content"].lower())
                self.assertIn("companion", msgs[0]["content"].lower())
                user_data = json.loads(msgs[1]["content"])
                self.assertNotIn("layers", user_data)
                self.assertEqual(user_data["companion"]["id"], "turtle")

    def test_interests_are_natural_props_never_clothing_stickers(self):
        for tag in family_story.INTEREST_PROPS:
            for lang in ("zh-Hans", "en"):
                brief = dict(language=lang, template="brush", pageCount=8, portrait=0,
                             ageBand="0-23", interests=[tag])
                pages = family_story.outline(brief)
                joined = "\n".join(pages)
                self.assertNotIn("贴纸", joined)
                self.assertNotIn("衣角", joined)
                self.assertNotIn("sticker", joined.lower())
                stories._validate_text(pages, brief, family_story.SCENES["brush"]["en" if lang == "en" else "zh"])


class CuratedIdeaTests(TestCase):
    def test_all_story_formats(self):
        self.assertEqual(len(family_story.IDEAS), 8)
        for key, ideas in family_story.IDEAS.items():
            self.assertEqual(len(ideas), 3)
            for language in ("zh-Hans", "en"):
                for count in (6, 8, 10, 12, 16):
                    outlines = set()
                    for i in range(3):
                        brief = stories._brief(dict(theme=key, template=key, portrait=1, idea=i,
                            language=language, pageCount=count, character="Alex", companion="turtle",
                            ageBand="0-23" if count in (6, 8, 10, 12) else "24-47"))
                        pages = family_story.outline(brief)
                        self.assertNotIn("@", "".join(pages))
                        self.assertEqual(len(pages), count)
                        stories._plan_pages({"pages": pages}, brief)
                        stories._validate_text(pages, brief, family_story.selected_idea(brief)["en" if language == "en" else "zh"])
                        outlines.add(tuple(pages))
                    self.assertEqual(len(outlines), 3)

    def test_invalid_option_does_not_change_topic(self):
        for index in (-1, 3, True, "1"):
            with self.assertRaises(core.APIError):
                stories._brief(dict(theme="trip", template="trip", portrait=1,
                                    language="en", pageCount=12, idea=index))


class StoryEngineUpgradeTests(TestCase):
    call = fixtures.EntitlementTests.call
    proof = fixtures.EntitlementTests.proof

    def setUp(self):
        fixtures.EntitlementTests.setUp(self)
        self.enterContext(patch.dict("os.environ", {"LEVELTALES_STORY_PROVIDER": "fixture",
                                                  "LEVELTALES_MONTHLY_STORIES": "1"}))
        self.family = self.parent["familyId"]

    def test_companion_quirks_and_active_interest_hooks(self):
        quirk_markers = {
            "bunnyPal": ("打结", "knot"),
            "turtle": ("花朵壳", "shell"),
            "bear": ("红领结", "red bow"),
            "bird": ("漏了三", "four"),
        }
        for comp_id, (zh_marker, en_marker) in quirk_markers.items():
            for lang, marker in (("zh-Hans", zh_marker), ("en", en_marker)):
                brief = family_story.configure(
                    dict(pageCount=8, language=lang, ageBand="0-23"),
                    dict(template="brush", portrait=0, companion=comp_id, interests=["恐龙"]),
                )
                profile = family_story.companion_profile(brief)
                self.assertTrue(profile["quirk"])
                self.assertTrue(profile["catchphrase"])
                pages = family_story.outline(brief)
                self.assertIn(marker, pages[0].lower())
                stories._validate_text(pages, brief, family_story.SCENES["brush"]["en" if lang == "en" else "zh"])

        for tag in family_story.INTEREST_PROPS:
            zh_open, en_open = family_story.INTEREST_PROPS[tag]
            self.assertNotIn("桌上摆着", zh_open)
            self.assertNotIn("贴纸", zh_open)
            self.assertNotIn("sticker", en_open.lower())
            for lang in ("zh-Hans", "en"):
                brief = family_story.configure(
                    dict(pageCount=8, language=lang, ageBand="0-23"),
                    dict(template="brush", portrait=0, idea=2, companion="bear", interests=[tag]),
                )
                pages = family_story.outline(brief)
                self.assertEqual(len(pages), 8)
                cb_mid = family_story.INTEREST_CALLBACKS[tag][0][1 if lang == "en" else 0]
                cb_end = family_story.INTEREST_CALLBACKS[tag][1][1 if lang == "en" else 0]
                self.assertIn(cb_mid, pages[3])
                self.assertIn(cb_end, pages[6])
                stories._validate_text(pages, brief, family_story.SCENES["brush"]["en" if lang == "en" else "zh"])

    def test_cloud_prompts_age_matrix_few_shot_and_sampling_params(self):
        age_markers = {
            "0-23": "onomatopoeia",
            "24-47": "personification",
            "48-71": "failed attempt",
            "72+": "dialogue banter",
        }
        for cls in (story_provider.DashScopeStoryProvider, story_provider.GPTStoryProvider):
            engine = cls("unused")
            base_brief = family_story.configure(
                dict(pageCount=8, language="zh-Hans", ageBand="24-47"),
                dict(template="brush", portrait=1, idea=0, interests=["恐龙"], companion="bear"),
            )
            fake_outline = json.dumps({"choices": [{"message": {"content": json.dumps({
                "title": "恐龙刷牙列车",
                "refrain": "刷呀刷，转个圈！",
                "companionQuirk": "勇气小熊紧张时扶正红领结",
                "pages": ["第一页。"] * 8,
            })}}]})
            with patch.object(engine, "_request", return_value=fake_outline) as req:
                outlined = engine.outline(base_brief)
                self.assertEqual(outlined, ["第一页。"] * 8)
                body = req.call_args.kwargs["body"]
                self.assertEqual(body["temperature"], 0.85)
                self.assertEqual(body["presence_penalty"], 0.3)
                sys_prompt = body["messages"][0]["content"]
                self.assertIn("Act 1", sys_prompt)
                self.assertIn("Act 4", sys_prompt)
                self.assertIn("inspiration", sys_prompt)
                self.assertIn("refrain", sys_prompt)
                self.assertIn("companionQuirk", sys_prompt)
                user_data = json.loads(body["messages"][1]["content"])
                self.assertTrue(user_data["companion"]["quirk"])
                self.assertTrue(user_data["companion"]["catchphrase"])

            for age_band, marker in age_markers.items():
                brief = dict(base_brief, ageBand=age_band)
                fake_book = json.dumps({"choices": [{"message": {"content": json.dumps({
                    "title": "泡泡列车", "anchor": "小芽", "pages": ["第一页。"] * 8,
                })}}]})
                with patch.object(engine, "_request", return_value=fake_book) as req:
                    engine.write(brief)
                    body = req.call_args.kwargs["body"]
                    self.assertEqual(body["temperature"], 0.8)
                    self.assertEqual(body["presence_penalty"], 0.3)
                    sys_prompt = body["messages"][0]["content"]
                    self.assertIn(marker, sys_prompt)
                    self.assertIn("它还没准备好", sys_prompt)
                    self.assertIn("一只小蜗牛", sys_prompt)
                    self.assertIn("One tiny finger", sys_prompt)
                    self.assertIn("Just two fingers for now", sys_prompt)
                    self.assertNotIn("spare", sys_prompt)
                    self.assertIn("visualAction", sys_prompt)
                    self.assertIn("interactionCue", sys_prompt)
                    self.assertIn("10-20", sys_prompt)

            # Model rejecting presence_penalty falls back cleanly without presence_penalty.
            fake_ok = json.dumps({"choices": [{"message": {"content": json.dumps({
                "title": "回退成功", "anchor": "小芽", "pages": ["第一页。"] * 8,
            })}}]})
            with patch.object(
                engine, "_request",
                side_effect=[core.APIError(502, "story_provider_response", retryable=True), fake_ok],
            ) as req:
                written = engine.write(base_brief)
                self.assertEqual(written["title"], "回退成功")
                self.assertEqual(req.call_count, 2)
                self.assertIn("presence_penalty", req.call_args_list[0].kwargs["body"])
                self.assertNotIn("presence_penalty", req.call_args_list[1].kwargs["body"])

            # inspect() keeps default sampling (no temperature / presence_penalty injected).
            checks = dict(safe=True, scene=True, identity=True, style=True, childSafe=True, private=True,
                          anatomy=True, continuity=True, action=True, slots={"companion": "absent"})
            with patch.object(engine, "_request", return_value=json.dumps(
                {"choices": [{"message": {"content": json.dumps(checks)}}]}
            )) as req:
                self.assertEqual(engine.inspect(b"", b"", json.dumps({"plushPresence": "none"})), "pass")
                inspect_body = req.call_args.kwargs["body"]
                self.assertNotIn("temperature", inspect_body)
                self.assertNotIn("presence_penalty", inspect_body)

    def test_dual_track_write_normalization_and_backward_compatibility(self):
        engine = story_provider.DashScopeStoryProvider("unused")
        brief = family_story.configure(
            dict(pageCount=8, language="zh-Hans", ageBand="24-47"),
            dict(template="brush", portrait=0, companion="turtle"),
        )
        dual_payload = {
            "title": "泡泡站长",
            "anchor": "小芽与小乌龟",
            "refrain": "扶正壳，一、二、三，稳稳走！",
            "pages": [
                {
                    "text": f"第{i}页，小芽刷呀刷……",
                    "visualAction": f"中景镜头，小芽踮脚举着牙刷，小乌龟在杯边扶正花朵壳第{i}幕",
                    "interactionCue": f"请和孩子一起张大嘴说啊第{i}次",
                }
                for i in range(1, 9)
            ],
        }
        with patch.object(engine, "_request", return_value=json.dumps(
            {"choices": [{"message": {"content": json.dumps(dual_payload, ensure_ascii=False)}}]}
        )):
            result = engine.write(brief)
            self.assertEqual(len(result["pages"]), 8)
            self.assertTrue(all(isinstance(p, str) for p in result["pages"]))
            self.assertEqual(result["refrain"], "扶正壳，一、二、三，稳稳走！")
            self.assertEqual(len(result["visualActions"]), 8)
            self.assertIn("扶正花朵壳", result["visualActions"][0])
            self.assertEqual(len(result["interactionCues"]), 8)

        legacy_payload = {"title": "旧版绘本", "anchor": "小芽", "pages": ["第一页。"] * 8}
        with patch.object(engine, "_request", return_value=json.dumps(
            {"choices": [{"message": {"content": json.dumps(legacy_payload, ensure_ascii=False)}}]}
        )):
            legacy = engine.write(brief)
            self.assertEqual(legacy["pages"], ["第一页。"] * 8)
            self.assertNotIn("visualActions", legacy)
            self.assertNotIn("interactionCues", legacy)

    def test_scene_visual_action_priority_and_fallback(self):
        brief = family_story.configure(
            dict(pageCount=8, language="zh-Hans", ageBand="24-47"),
            dict(template="brush", portrait=0, companion="bear"),
        )
        pages = ["她心里有点紧张……"] * 8

        fallback_scene = json.loads(family_story.scene(brief, 2, pages))
        self.assertEqual(fallback_scene["requiredScene"], "她心里有点紧张……")
        self.assertNotIn("storyText", fallback_scene)

        explicit = "特写镜头，小芽攥紧牙刷鼓起腮帮，勇气小熊在洗手台边偷偷扶正红领结"
        explicit_scene = json.loads(family_story.scene(brief, 2, pages, visual_action=explicit))
        self.assertEqual(explicit_scene["requiredScene"], explicit)
        self.assertEqual(explicit_scene["storyText"], "她心里有点紧张……")
        self.assertEqual(explicit_scene["plushPresence"], "required")

        dict_pages = [{"text": "她心里有点紧张……", "visualAction": "全景镜头，小芽在镜子前大笑着挥舞泡泡"}] * 8
        dict_scene = json.loads(family_story.scene(brief, 2, dict_pages))
        self.assertEqual(dict_scene["requiredScene"], "全景镜头，小芽在镜子前大笑着挥舞泡泡")

    def test_visual_action_flows_from_write_to_illustrate_and_clears_on_edit(self):
        class DualTrackProvider(Check):
            def write(self, brief):
                return {
                    "title": "红领结大冒险",
                    "anchor": family_story.LOOKS[brief["portrait"]],
                    "refrain": "扶好红领结，呼——勇敢开工！",
                    "pages": [
                        {
                            "text": f"第{i}页，勇气小熊深吸一口气……" if i < 8 else "第8页，勇气小熊露出大笑！",
                            "visualAction": f"具象动作第{i}页：小芽蹲在床边，勇气小熊双手扶正红领结并眨眼",
                            "interactionCue": f"第{i}页互动：一起深吸一口气呼——",
                        }
                        for i in range(1, 9)
                    ],
                }

        plan = self.call("POST", "/read-along/plans", dict(
            template="brush", portrait=0, theme="brush", language="zh-Hans",
            pageCount=8, requestId=core.new_id(), companion="bear",
        ))
        stories.plan_worker(self.db)
        draft = self.call("GET", "/read-along/plans/" + plan["id"])
        confirmed = self.call("POST", "/read-along/plans/" + plan["id"] + "/confirm", {
            "pages": draft["pages"], "usePack": True,
        })
        story_path = "/read-along/stories/" + confirmed["storyId"]

        engine = DualTrackProvider()
        with patch.object(engine, "illustrate", wraps=engine.illustrate) as draw:
            for _ in range(3):
                if not stories.worker(self.db, engine):
                    break
            sample = self.call("GET", story_path)
            self.assertEqual(sample["state"], "sample")
            self.assertEqual(sample["brief"]["refrain"], "扶好红领结，呼——勇敢开工！")
            self.assertEqual(len(sample["brief"]["visualActions"]), 8)
            self.assertEqual(len(sample["brief"]["interactionCues"]), 8)
            first_scene = json.loads(draw.call_args_list[0].args[1])
            self.assertEqual(first_scene["requiredScene"], "具象动作第1页：小芽蹲在床边，勇气小熊双手扶正红领结并眨眼")
            self.assertEqual(first_scene["storyText"], "第1页，勇气小熊深吸一口气……")

            self.call("POST", story_path + "/approve", {"reviewKey": sample["reviewKey"]})
            for _ in range(15):
                if not stories.worker(self.db, engine):
                    break
            reviewed = self.call("GET", story_path)
            self.assertEqual(reviewed["state"], "review_art")
            second_scene = json.loads(draw.call_args_list[1].args[1])
            self.assertEqual(second_scene["requiredScene"], "具象动作第2页：小芽蹲在床边，勇气小熊双手扶正红领结并眨眼")

            # Editing page 2 clears stale visualAction for page 2 only.
            edited_pages = list(reviewed["pages"])
            edited_pages[1] = "小芽改成了去阳台看月亮。"
            edited = self.call("POST", story_path + "/edit", {
                "reviewKey": reviewed["reviewKey"], "pages": edited_pages,
            })
            self.assertEqual(edited["brief"]["visualActions"][1], "")
            self.assertTrue(edited["brief"]["visualActions"][0])

    def test_golden_opening_hook_prompts_and_outline_parent_hook_parsing(self):
        for cls in (story_provider.DashScopeStoryProvider, story_provider.GPTStoryProvider):
            engine = cls("unused")
            brief = family_story.configure(
                dict(pageCount=8, language="zh-Hans", ageBand="24-47", parentHook="should-not-leak"),
                dict(template="brush", portrait=0, idea=0, companion="bear"),
            )
            fake_outline = json.dumps({"choices": [{"message": {"content": json.dumps({
                "title": "嘴巴贴了休业条",
                "parentHook": "把不肯刷牙变成“嘴巴休业条”通关游戏，孩子最爱抢着当小站长发车。",
                "refrain": "呜呜刷呀刷，白山转个圈——下一站！",
                "pages": ["嘴巴贴了张“今日休业”纸条，牙刷咚咚敲门。"] + ["后续一页。"] * 7,
            }, ensure_ascii=False)}}]})
            with patch.object(engine, "_request", return_value=fake_outline) as req:
                outlined = engine.outline(brief)
                self.assertIsInstance(outlined, list)
                self.assertIsInstance(outlined, family_story.OutlinePages)
                self.assertEqual(outlined[0], "嘴巴贴了张“今日休业”纸条，牙刷咚咚敲门。")
                self.assertEqual(outlined.title, "嘴巴贴了休业条")
                self.assertIn("嘴巴休业条", outlined.parent_hook)
                self.assertEqual(outlined.refrain, "呜呜刷呀刷，白山转个圈——下一站！")
                as_dict = outlined.to_dict()
                self.assertEqual(as_dict["title"], "嘴巴贴了休业条")
                self.assertEqual(as_dict["pages"], list(outlined))
                self.assertEqual(as_dict["beats"], list(outlined))
                self.assertEqual(as_dict["parentHook"], outlined.parent_hook)
                self.assertEqual(as_dict["refrain"], outlined.refrain)
                body = req.call_args.kwargs["body"]
                sys_prompt = body["messages"][0]["content"]
                self.assertIn("Golden Opening Hook", sys_prompt)
                self.assertIn("大门关啦", sys_prompt)
                self.assertNotIn("今日休业", sys_prompt)
                self.assertIn("爱上刷牙", sys_prompt)
                self.assertIn("parentHook", sys_prompt)
                user_data = json.loads(body["messages"][1]["content"])
                self.assertNotIn("parentHook", user_data)

            fake_book = json.dumps({"choices": [{"message": {"content": json.dumps({
                "title": "嘴巴贴了休业条", "anchor": "小芽", "pages": ["第一页。"] * 8,
            }, ensure_ascii=False)}}]})
            with patch.object(engine, "_request", return_value=fake_book) as req:
                engine.write(brief)
                sys_prompt = req.call_args.kwargs["body"]["messages"][0]["content"]
                self.assertIn("Golden Opening Hook", sys_prompt)
                self.assertIn("大门关啦", sys_prompt)
                self.assertNotIn("今日休业", sys_prompt)
                self.assertIn("学会分享", sys_prompt)

    def test_all_family_scene_hooks_and_fixture_outline_bundle(self):
        self.assertEqual(set(family_story.SCENE_HOOKS), set(family_story.SCENES))
        for key in family_story.SCENES:
            for lang in ("zh-Hans", "en"):
                brief = family_story.configure(
                    dict(pageCount=8, language=lang, ageBand="24-47"),
                    dict(template=key, portrait=0, idea=0),
                )
                pages = family_story.outline(brief)
                self.assertIsInstance(pages, family_story.OutlinePages)
                self.assertEqual(len(pages), 8)
                self.assertTrue(pages.parent_hook)
                self.assertTrue(pages.refrain)
                core._safety(pages.parent_hook)
                core._safety(pages.refrain)
                stories._check_family_language([pages.parent_hook, pages.refrain])
                if lang == "zh-Hans":
                    self.assertTrue(22 <= len(pages.parent_hook) <= 45, (key, len(pages.parent_hook), pages.parent_hook))
                else:
                    words = len(pages.parent_hook.split())
                    self.assertTrue(12 <= words <= 25, (key, words, pages.parent_hook))
                bundle = family_story.outline_bundle(brief)
                self.assertEqual(bundle["pages"], list(pages))
                self.assertEqual(bundle["beats"], list(pages))
                self.assertTrue(bundle["title"])
                self.assertEqual(bundle["parentHook"], pages.parent_hook)
                self.assertEqual(bundle["refrain"], pages.refrain)

    def test_six_and_ten_page_ai_custom_workflow_and_providers(self):
        # 1. configure() accepts (6, 8, 10, 12, 16) and rejects unsupported counts.
        for valid in (6, 8, 10, 12, 16):
            configured = family_story.configure(
                dict(pageCount=valid, language="zh-Hans", ageBand="0-23"),
                dict(template="brush", portrait=0, companion="bear", interests=["恐龙", "太空"]),
            )
            self.assertEqual(configured["pageCount"], valid)
        for invalid in (4, 7, 9, 14, 20):
            with self.assertRaisesRegex(core.APIError, "invalid_family_template"):
                family_story.configure(
                    dict(pageCount=invalid, language="zh-Hans", ageBand="24-47"),
                    dict(template="brush", portrait=0),
                )

        # 2. 6-page and 10-page outlines weave companion quirks + multi-page interest hooks under ageBand 0-23.
        for count in (6, 10):
            for lang in ("zh-Hans", "en"):
                brief = family_story.configure(
                    dict(pageCount=count, language=lang, ageBand="0-23", character="Alex" if lang == "en" else "小芽"),
                    dict(template="trip", portrait=0, idea=1, companion="bird", interests=["恐龙", "彩虹"]),
                )
                pages = family_story.outline(brief)
                self.assertEqual(len(pages), count)
                stories._plan_pages({"pages": pages}, brief)
                stories._validate_text(pages, brief, family_story.selected_idea(brief)["en" if lang == "en" else "zh"])
                comp_name = family_story.COMPANIONS["bird"]["en" if lang == "en" else "zh"]
                comp_hits = [idx for idx, line in enumerate(pages) if comp_name in line]
                self.assertGreaterEqual(len(comp_hits), 3, (count, lang, comp_hits))
                self.assertEqual((comp_hits[0], comp_hits[-1]), (0, count - 1))
                prop = family_story.INTEREST_PROPS["恐龙"][1 if lang == "en" else 0]
                cb_mid = family_story.INTEREST_CALLBACKS["彩虹"][0][1 if lang == "en" else 0]
                cb_end = family_story.INTEREST_CALLBACKS["恐龙"][1][1 if lang == "en" else 0]
                self.assertIn(prop, pages[0])
                self.assertTrue(any(cb_mid in line for line in pages[1:-1]))
                self.assertTrue(any(cb_end in line for line in pages[1:]))
                first_scene = json.loads(family_story.scene(brief, 1, pages))
                last_scene = json.loads(family_story.scene(brief, count, pages))
                self.assertEqual(first_scene["plushPresence"], "required")
                self.assertEqual(last_scene["plushPresence"], "required")
                self.assertNotIn("Father is away", first_scene["rule"])
                self.assertIn("Father is away", last_scene["rule"])

            # 3. Cloud providers receive matching pageCount and storySeed beat count for 6 and 10 pages.
            for cls in (story_provider.DashScopeStoryProvider, story_provider.GPTStoryProvider):
                engine = cls("unused")
                brief = family_story.configure(
                    dict(pageCount=count, language="zh-Hans", ageBand="24-47"),
                    dict(template="brush", portrait=0, idea=0, companion="turtle", interests=["火车"]),
                )
                fake_outline = json.dumps({"choices": [{"message": {"content": json.dumps({
                    "title": "小火车出发",
                    "parentHook": "把刷牙变成小火车进站游戏，孩子最爱数着站台张大嘴。",
                    "refrain": "呜呜进站啦！",
                    "pages": [f"第{i}页，小火车开动啦。" for i in range(1, count + 1)],
                }, ensure_ascii=False)}}]})
                with patch.object(engine, "_request", return_value=fake_outline) as req:
                    outlined = engine.outline(brief)
                    self.assertEqual(len(outlined), count)
                    user_data = json.loads(req.call_args.kwargs["body"]["messages"][1]["content"])
                    self.assertEqual(user_data["pageCount"], count)
                    self.assertEqual(len(user_data["storySeed"]["beats"]), count)

                fake_book = json.dumps({"choices": [{"message": {"content": json.dumps({
                    "title": "小火车出发",
                    "anchor": "小芽与小乌龟",
                    "pages": [
                        {"text": f"第{i}页，咔嚓刷干净！", "visualAction": f"第{i}页小芽笑着刷牙"}
                        for i in range(1, count + 1)
                    ],
                }, ensure_ascii=False)}}]})
                with patch.object(engine, "_request", return_value=fake_book):
                    written = engine.write(brief)
                    self.assertEqual(len(written["pages"]), count)
                    self.assertEqual(len(written["visualActions"]), count)

        # 4. End-to-end 6-page & 10-page templated plan -> confirm -> art -> publish each charges 1 credit.
        with self.db:
            credits._apply(self.db, self.family, self.proof())
            credits._apply(self.db, self.family, self.proof(
                productId="leveltales.story.5", type="Consumable", transactionId="8610",
            ))
        for expected_used, count in enumerate((6, 10), 1):
            plan = self.call("POST", "/read-along/plans", dict(
                template="school", portrait=0, theme="school", language="zh-Hans",
                ageBand="0-23", pageCount=count, companion="bunnyPal", interests=["恐龙"],
                requestId=core.new_id(),
            ))
            self.assertTrue(stories.plan_worker(self.db))
            draft = self.call("GET", "/read-along/plans/" + plan["id"])
            self.assertEqual(draft["state"], "draft")
            self.assertEqual(len(draft["pages"]), count)
            self.assertTrue(draft["parentHook"])
            self.assertTrue(draft["refrain"])
            confirmed = self.call("POST", "/read-along/plans/" + plan["id"] + "/confirm", {
                "pages": draft["pages"], "usePack": True,
            })
            self.assertEqual(credits.snapshot(self.db, self.family)["storiesReserved"], 1)
            story_path = "/read-along/stories/" + confirmed["storyId"]
            for _ in range(3):
                if not stories.worker(self.db, Check()):
                    break
            sample = self.call("GET", story_path)
            self.assertEqual((sample["state"], sample["art"]), ("sample", [1]))
            self.call("POST", story_path + "/approve", {"reviewKey": sample["reviewKey"]})
            for _ in range(count + 2):
                if not stories.worker(self.db, Check()):
                    break
            reviewed = self.call("GET", story_path)
            self.assertEqual(reviewed["state"], "review_art")
            self.assertEqual(reviewed["art"], list(range(1, count + 1)))
            published = self.call("POST", story_path + "/publish", {
                "reviewKey": reviewed["reviewKey"], "confirm": True,
            })
            self.assertEqual(published["state"], "ready")
            snap = credits.snapshot(self.db, self.family)
            self.assertEqual((snap["storiesUsed"], snap["storiesReserved"]), (expected_used, 0))

    def test_v2_stories_and_ideas_non_preachy_titles_and_full_page_counts(self):
        expected_pairs = {
            "school": ("入园舍不得分", "口袋里的三个抱抱"),
            "brush": ("闭嘴不肯刷牙", "谁把火车停住了？"),
            "sleep": ("关灯怕黑找妈", "歪耳朵，今晚留下来好吗？"),
            "shot": ("打针紧张发抖", "小熊怎么变重了？"),
            "trip": ("爸爸出差想家", "爸爸把晚安藏在月亮里"),
            "share": ("抢玩具闹脾气", "船长，往哪儿开？"),
            "pacifier": ("睡前想念奶嘴", "奶嘴今晚睡哪儿？"),
            "baby": ("有了二宝争宠", "妈妈，数到三再走"),
        }
        banned_preachy = (
            "第一次上幼儿园", "爱上刷牙", "自己睡觉", "勇敢打针",
            "学会分享", "戒掉奶嘴", "迎接弟弟妹妹", "小火车下一站轮到谁", "奶嘴的小床",
        )
        stories_raw = json.loads((family_story.ROOT / "stories.json").read_text())
        ideas_raw = json.loads((family_story.ROOT / "ideas.json").read_text())
        self.assertEqual(len(stories_raw), 8)
        self.assertEqual(len(ideas_raw), 16)
        for item in stories_raw:
            self.assertEqual((item["title"], item["zh"]), expected_pairs[item["id"]])
            for field in ("chinese", "english", "extraChinese", "extraEnglish"):
                self.assertEqual(len(item[field]), 8)
        for item in ideas_raw:
            self.assertEqual(item["title"], expected_pairs[item["id"]][0])
            self.assertTrue(item["zh"] and item["en"])
            for field in ("chinese", "english", "extraChinese", "extraEnglish"):
                self.assertEqual(len(item[field]), 8)
        combined_titles = " ".join(it["title"] + " " + it["zh"] for it in stories_raw + ideas_raw)
        for old_title in banned_preachy:
            self.assertNotIn(old_title, combined_titles)
        # Share idea #1 aligns with cardboard rocket suspense rather than old train sharing.
        self.assertIn("船长", family_story.IDEAS["share"][0]["zh"])
        self.assertIn("飞船", family_story.IDEAS["share"][0]["chinese"][0])
        self.assertIn("飞船", family_story.IDEAS["share"][1]["zh"])
        self.assertIn("纸箱飞船", family_story.SCENE_HOOKS["share"]["parentHookZh"])
        self.assertIn("沙漏", family_story.SCENE_HOOKS["baby"]["parentHookZh"])

        # All 8 scenes x 5 page counts x bilingual pass validation and weave companion catchphrases on motif > 0.
        for key in family_story.SCENES:
            for lang in ("zh-Hans", "en"):
                for count in (6, 8, 10, 12, 16):
                    brief = family_story.configure(
                        dict(pageCount=count, language=lang, ageBand="0-23",
                             character="Alex" if lang == "en" else "小芽", motif=2),
                        dict(template=key, portrait=0, idea=1, companion="bird", interests=["恐龙"]),
                    )
                    pages = family_story.outline(brief)
                    self.assertEqual(len(pages), count)
                    self.assertEqual(pages.title, family_story.selected_idea(brief)["en" if lang == "en" else "zh"])
                    stories._plan_pages({"pages": pages}, brief)
                    stories._validate_text(pages, brief, pages.title)
                    catch = family_story.COMPANIONS["bird"]["catchphraseEn" if lang == "en" else "catchphraseZh"]
                    self.assertIn(catch, pages[0])
                    self.assertNotIn("安静陪在旁边", "\n".join(pages))

    def test_v2_few_shot_and_dramatic_prompt_rules_and_twist_styles(self):
        few_shot = story_provider.PLAYFUL_FEW_SHOT
        self.assertNotIn("今天，", few_shot)
        self.assertNotIn("今天……", few_shot)
        self.assertNotIn("Today,", few_shot)
        self.assertIn("Chinese Excerpt A", few_shot)
        self.assertIn("Chinese Excerpt B", few_shot)
        self.assertIn("English Excerpt C", few_shot)
        self.assertNotIn("屏幕外的小朋友", few_shot)
        self.assertNotIn("Psst—hey you!", few_shot)
        self.assertIn("timing and warmth", few_shot)

        age_24 = story_provider.AGE_STYLE_MATRIX["24-47"]
        self.assertNotIn("fourth wall", age_24.lower())
        self.assertIn("leave time", age_24.lower())
        self.assertIn("Action -> Page-Turn Payoff", age_24)
        for band in ("48-71", "72+"):
            self.assertIn("Rule of 3", story_provider.AGE_STYLE_MATRIX[band])

        for cls in (story_provider.DashScopeStoryProvider, story_provider.GPTStoryProvider):
            engine = cls("unused")
            for twist, marker in (
                ("companion_oops", "Twist Style (companion_oops)"),
                ("kid_boss", "Twist Style (kid_boss)"),
                ("", ""),
            ):
                brief = family_story.configure(
                    dict(pageCount=8, language="zh-Hans", ageBand="48-71"),
                    dict(template="share", portrait=0, idea=0, companion="turtle"),
                )
                if twist:
                    brief["twistStyle"] = twist
                fake_outline = json.dumps({"choices": [{"message": {"content": json.dumps({
                    "title": "船长，往哪儿开？", "pages": ["第一页。"] * 8,
                }, ensure_ascii=False)}}]})
                with patch.object(engine, "_request", return_value=fake_outline) as req:
                    engine.outline(brief)
                    sys_prompt = req.call_args.kwargs["body"]["messages"][0]["content"]
                    self.assertIn("Action -> Page-Turn Payoff", sys_prompt)
                    self.assertIn("禁止一劝就秒乖", sys_prompt)
                    self.assertIn("Rule of 3", sys_prompt)
                    if marker:
                        self.assertIn(marker, sys_prompt)
                    else:
                        self.assertNotIn("Twist Style (", sys_prompt)

                fake_book = json.dumps({"choices": [{"message": {"content": json.dumps({
                    "title": "船长，往哪儿开？", "anchor": "小芽", "pages": ["第一页。"] * 8,
                }, ensure_ascii=False)}}]})
                with patch.object(engine, "_request", return_value=fake_book) as req:
                    engine.write(dict(brief, title="船长，往哪儿开？"))
                    body = req.call_args.kwargs["body"]
                    sys_prompt = body["messages"][0]["content"]
                    user_data = json.loads(body["messages"][1]["content"])
                    self.assertIn("Action -> Page-Turn Payoff", sys_prompt)
                    self.assertIn("禁止一劝就秒乖", sys_prompt)
                    self.assertEqual(user_data.get("title"), "船长，往哪儿开？")
                    if marker:
                        self.assertIn(marker, sys_prompt)
                        self.assertEqual(user_data.get("twistStyle"), twist)
                    else:
                        self.assertNotIn("Twist Style (", sys_prompt)
                        self.assertNotIn("twistStyle", user_data)

    def test_polished_templates_ideas_companions_and_prompt_alignment(self):
        stories_text = (family_story.ROOT / "stories.json").read_text(encoding="utf-8")
        ideas_text = (family_story.ROOT / "ideas.json").read_text(encoding="utf-8")
        combined = stories_text + "\n" + ideas_text
        for forbidden in (
            "父子俩", "笨蛋", "打鼓的在我这儿", "Bear's heart drummed",
            "唱男低音", "豌豆冷笑话", "一肚子奇闻", "突然袭击",
            "声波飞机", "声波纸飞机", "不会写拼音",
        ):
            self.assertNotIn(forbidden, combined)

        shot = family_story.SCENES["shot"]
        self.assertIn("自己的小心脏在咚咚打小鼓", shot["chinese"][2])
        self.assertIn("stethoscope", shot["english"][2])
        self.assertIn("own chest", shot["english"][2])
        self.assertIn("tiny drum", shot["english"][2])
        self.assertNotIn("Bear's heart", shot["english"][2])
        self.assertIn("被子裹好@和小熊两只小饺子", family_story.SCENES["sleep"]["chinese"][0])

        motifs_blob = " ".join(zh + " " + en for zh, en in family_story.COMPANION_MOTIFS)
        for bad_motif in ("偷笑接茬", "差点踩空", "叉腰抢答", "yelled"):
            self.assertNotIn(bad_motif, motifs_blob)
        for tag, (zh_prop, _) in family_story.INTEREST_PROPS.items():
            self.assertNotIn("你", zh_prop, tag)
        companions_blob = json.dumps(family_story.COMPANIONS, ensure_ascii=False)
        for bad_comp in ("别挠痒痒", "怕痒的肚子", "挺起红领结", "抢拍", "等你帮忙", "扶正壳"):
            self.assertNotIn(bad_comp, companions_blob)
        self.assertEqual(family_story.COMPANIONS["turtle"]["midEn"], "Little Turtle counted steadily to three.")
        self.assertIn("稳稳往前开", family_story.INTEREST_CALLBACKS["火车"][0][0])
        self.assertIn("reminding everyone to breathe slow.", family_story.INTEREST_CALLBACKS["海洋"][0][1])
        self.assertIn("帮大家想出了新办法", family_story.INTEREST_CALLBACKS["彩虹"][0][0])

        self.assertIn("缩在被窝里怕黑的孩子", family_story.SCENE_HOOKS["sleep"]["parentHookZh"])
        self.assertIn("爸爸没有骗说打针不疼", family_story.SCENE_HOOKS["shot"]["parentHookZh"])
        self.assertIn("星星奖", family_story.SCENE_HOOKS["shot"]["parentHookZh"])
        self.assertIn("你好呀", family_story.SCENE_HOOKS["school"]["refrainZh"])
        self.assertNotEqual(family_story.SCENE_HOOKS["school"]["refrainZh"], "噗。")

        no_comp_zh = family_story.outline(dict(
            language="zh-Hans", template="sleep", pageCount=8, portrait=0, motif=2, previousStory="prev",
        ))
        self.assertIn("新的故事悄悄开场啦！", no_comp_zh[0])
        self.assertNotIn("第二天", no_comp_zh[0])
        self.assertNotIn("摔进软枕头", "\n".join(no_comp_zh))
        no_comp_en = family_story.outline(dict(
            language="en", template="sleep", pageCount=8, portrait=0, motif=2, previousStory="prev",
        ))
        self.assertIn("A brand-new adventure began.", no_comp_en[0])
        self.assertNotIn("morning", no_comp_en[0].lower())

        age_0_23 = story_provider.AGE_STYLE_MATRIX["0-23"]
        self.assertIn("demonstrated by the storybook characters", age_0_23)
        self.assertIn("interactionCue", age_0_23)
        self.assertIn("never put narrator commands in story text", age_0_23)
        self.assertNotIn("physical callouts", age_0_23)
        few_shot = story_provider.PLAYFUL_FEW_SHOT
        self.assertIn("穿袜子的小脚丫", few_shot)
        self.assertIn("小芽把伞往旁边挪了挪", few_shot)
        self.assertIn("Just two fingers for now", few_shot)
        self.assertNotIn("spare", few_shot)

        engine = story_provider.DashScopeStoryProvider("unused")
        brief = family_story.configure(
            dict(pageCount=8, language="zh-Hans", ageBand="0-23"),
            dict(template="brush", portrait=0, companion="bear"),
        )
        fake_outline = json.dumps({"choices": [{"message": {"content": json.dumps({
            "title": "泡泡火车", "pages": ["第一页。"] * 8,
        }, ensure_ascii=False)}}]})
        with patch.object(engine, "_request", return_value=fake_outline) as req:
            engine.outline(brief)
            outline_prompt = req.call_args.kwargs["body"]["messages"][0]["content"]
            self.assertIn("optional short recurring refrain if helpful", outline_prompt)
            self.assertNotIn("first catchy rhythmic refrain", outline_prompt)
            self.assertNotIn("今日休业", outline_prompt)
            self.assertIn("大门关啦", outline_prompt)
