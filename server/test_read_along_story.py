from contextlib import closing
import io
import math
import struct
import wave
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import patch

from server import app, core, read_along_entitlements, read_along_story, read_along_system_story, test_voice_queue, voice
from server.story_provider import MockStoryProvider
from server.provider import FakeProvider, ProviderError


class InterruptArt(MockStoryProvider):
    def __init__(self):
        self.calls = []
        self.first = True

    def draw(self, anchor, text):
        self.calls.append((anchor, text))
        if self.first and len(self.calls) == 3:
            self.first = False
            raise core.APIError(503, "story_provider_unavailable", retryable=True)
        return super().draw(anchor, text)


class StoryTests(TestCase):
    def setUp(self):
        root = Path(self.enterContext(TemporaryDirectory()))
        self.enterContext(patch.dict("os.environ", {"LEVELTALES_STORY_PROVIDER": "fixture",
                                                    "LEVELTALES_REVOCATIONS_DB": str(root / "ledger.db")}))
        self.db = self.enterContext(closing(core.connect(root / "test.db")))
        app.install(self.db)
        with self.db:
            self.parent = core.provision(self.db, role="parent", adult=True)
            self.child = core.provision(self.db, role="child", family=self.parent["familyId"])

    def request(self, method, path="", body=None, actor=None):
        return app.dispatch(self.db, method, "/v1/read-along/stories" + path, body or {},
                            bearer=(actor or self.parent)["token"])[1]

    def review(self, path):
        return {"reviewKey": self.request("GET", path)["reviewKey"]}

    def create(self, language):
        return self.request("POST", body={"theme": "A garden", "language": language,
                                          "pageCount": 8, "requestId": core.new_id()})

    def drain(self, engine=None):
        for _ in range(30):
            if not read_along_story.worker(self.db, provider=engine):
                return
        self.fail("unfinished work")

    def test_paid_audio_redo_limit_survives_clip_expiry(self):
        story = self.create("en")["id"]
        family = self.parent["familyId"]
        with self.assertRaisesRegex(core.APIError, "read_along_audio_redo_paid"), self.db:
            read_along_entitlements.charge_audio_redo(self.db, family, story, "segment:first")
        with self.db, patch.dict("os.environ", {"LEVELTALES_STORY_AUDIO_REDOS": "1"}):
            self.db.execute("INSERT INTO read_along_storekit VALUES (?,?,0,0)", ("paid", family))
            read_along_entitlements.charge_audio_redo(self.db, family, story, "segment:first")
            self.db.execute("DELETE FROM read_along_revoice WHERE story=?", (story,))
            with self.assertRaisesRegex(core.APIError, "audio_redo_expired"):
                read_along_entitlements.charge_audio_redo(self.db, family, story, "segment:first")
            with self.assertRaisesRegex(core.APIError, "story_segment_limit"):
                read_along_entitlements.charge_audio_redo(self.db, family, story, "edition:second")

    def test_confirmed_role_is_bound_to_final_pages(self):
        from server.test_voice_roles import StubSpeech
        transport = StubSpeech()
        with patch.dict("os.environ", {"LEVELTALES_SYSTEM_STORY_NARRATION": "cosyvoice"}):
            path = "/" + self.create("en")["id"]
            self.drain()
            self.request("POST", path + "/illustrate")
            self.drain()
            confirmation = {**self.review(path), "confirm": True, "scene": "bedtime"}
            with self.assertRaises(core.APIError):
                self.request("POST", path + "/publish", {**confirmation, "voiceVariant": "child_character"})
            job = self.request("POST", path + "/publish", {**confirmation, "voiceVariant": "english_native-us"})
            self.assertEqual(job["scene"], "bedtime")
            for _ in range(8):
                self.assertTrue(read_along_system_story.worker(self.db, transport=transport))
            self.assertEqual([call[2] for call in transport.calls], job["pages"])
            manifest = app.dispatch(self.db, "GET", "/v1/read-along/story-narration/" + job["versionId"] + "/manifest",
                                    {}, bearer=self.child["token"])[1]
            self.assertEqual(manifest["variant"], "english_native-us")
            self.assertTrue(manifest["pageOnly"])

    def test_system_narration_only_after_final_confirmation_and_reuses_audio(self):
        class Transport:
            def __init__(self):
                self.calls = []

            def synthesis(self, model, speaker, text, language, rate):
                self.calls.append((model, speaker, text, language, rate))
                output = io.BytesIO()
                with wave.open(output, "wb") as file:
                    file.setparams((1, 2, 24_000, 0, "NONE", "not compressed"))
                    samples = [int(4000*math.sin(i*0.09)) for i in range(4800)]
                    file.writeframes(struct.pack("<4800h", *samples))
                return output.getvalue()

        engine = Transport()
        with patch.dict("os.environ", {"LEVELTALES_SYSTEM_STORY_NARRATION": "cosyvoice"}):
            for index in range(2):
                if index == 1:
                    with self.db:
                        self.db.execute("INSERT INTO read_along_storekit VALUES (?,?,0,0)",
                                        ("fixture", self.parent["familyId"]))
                path = "/" + self.create("en")["id"]
                self.drain()
                self.request("POST", path + "/illustrate")
                self.drain()
                self.assertFalse(read_along_system_story.worker(self.db, transport=engine))
                calls_before = len(engine.calls)
                job = self.request("POST", path + "/publish", {**self.review(path), "confirm": True})
                self.assertEqual((job["state"], job["systemNarration"]), ("audio", True))
                self.assertEqual(read_along_entitlements.snapshot(self.db, self.parent["familyId"])["storiesReserved"], 1)
                for _ in range(8):
                    self.assertTrue(read_along_system_story.worker(self.db, transport=engine))
                self.assertFalse(read_along_system_story.worker(self.db, transport=engine))
                self.assertEqual(self.request("GET", path)["state"], "ready")
                route = "/v1/read-along/story-narration/" + job["versionId"]
                auth = {"bearer": self.child["token"]}
                manifest = app.dispatch(self.db, "GET", route + "/manifest", {}, **auth)[1]
                self.assertEqual(len(manifest["pages"]), 8)
                for _ in range(2):
                    self.assertTrue(app.dispatch(self.db, "GET", route + "/1?release=" + manifest["releaseId"], {}, **auth)[1].startswith(b"RIFF"))
                self.assertGreater(calls_before if index else len(engine.calls), 0)
                if index:
                    self.assertEqual(len(engine.calls), calls_before)
                with self.db:
                    outsider = core.provision(self.db, role="parent", adult=True)
                with self.assertRaises(core.APIError):
                    app.dispatch(self.db, "GET", route + "/manifest", {}, bearer=outsider["token"])
            with self.db:
                read_along_story.erase_member(self.db, self.parent["memberId"])
            self.assertEqual(self.db.execute("SELECT COUNT(*) FROM story_system_clip").fetchone()[0], 0)

    def test_english_and_chinese_ready_only_after_confirming_illustrations(self):
        with self.db:
            self.db.execute("INSERT INTO read_along_storekit VALUES (?, ?, 1, 0)", ("fixture", self.parent["familyId"]))
        for language, edit in (("en", "A tiny rabbit finds a seed."), ("zh-Hans", "小兔找到一颗种子。")):
            job = self.create(language)
            path = "/" + job["id"]
            self.drain()
            story = self.request("GET", path)
            self.assertEqual(story["state"], "review_text")
            self.assertEqual(len(story["pages"]), 8)
            with self.assertRaises(core.APIError):
                self.request("GET", path, actor=self.child)
            with self.assertRaises(core.APIError):
                self.request("POST", path + "/publish", {**self.review(path), "confirm": True})
            story["pages"][1] = edit
            self.request("POST", path + "/edit", {**self.review(path), "pages": story["pages"]})
            self.request("POST", path + "/illustrate")
            self.drain()
            approved = self.request("GET", path)
            self.assertEqual(approved["art"], list(range(1, 9)))
            self.assertEqual(approved["pages"][1], edit)
            self.assertIsNone(approved["bookId"])
            published = self.request("POST", path + "/publish", {**self.review(path), "confirm": True})
            self.assertEqual(published["state"], "ready")
            self.assertEqual(self.request("POST", path + "/publish", {**self.review(path), "confirm": True})["bookId"], published["bookId"])

    def test_retries_only_missing_art_and_uses_one_character_anchor(self):
        path = "/" + self.create("en")["id"]
        worker = InterruptArt()
        self.drain(worker)
        self.request("POST", path + "/illustrate")
        self.drain(worker)
        self.assertEqual(self.request("GET", path)["art"], [1, 2])
        self.assertEqual(self.request("GET", path)["state"], "failed")
        self.request("POST", path + "/retry")
        self.drain(worker)
        self.assertEqual(self.request("GET", path)["art"], list(range(1, 9)))
        self.assertEqual(len(worker.calls), 9)
        self.assertEqual(len({anchor for anchor, _ in worker.calls}), 1)
        first_art = self.request("GET", path + "/art/1")
        self.request("POST", path + "/redraw/2", self.review(path))
        self.drain(worker)
        self.assertEqual(self.request("GET", path + "/art/1"), first_art)
        self.assertEqual(len(worker.calls), 10)

    def test_moon_family_voice(self):
        with self.db:
            self.db.execute("INSERT INTO read_along_storekit VALUES (?,?,0,0)", ("paid", self.parent["familyId"]))
        self.owner = core.provision(self.db, role="adult", family=self.parent["familyId"], adult=True)
        self.db.commit()
        self.call = lambda actor, method, path, body=None: app.dispatch(
            self.db, method, "/v1" + path, body or {}, bearer=actor["token"])[1]
        self.media = Path(self.db.execute("PRAGMA database_list").fetchone()[2]).parent / "media"
        with patch.dict("os.environ", {"LEVELTALES_MONTHLY_STORIES": "2", "LEVELTALES_MEDIA_ROOT": str(self.media)}):
            test_voice_queue.VoiceWorkerTests.submit_voice(self)
            voice.worker(self.db, max_jobs=20)
            self.call(self.owner, "POST", self.voice_path + "/preview")
            self.call(self.owner, "GET", self.voice_path + "/preview")
            self.call(self.owner, "POST", self.voice_path + "/activate", {"previewConfirmed": True})
            route = "/read-along/plans"
            vid = self.v["voiceRevisionId"]
            with self.assertRaisesRegex(core.APIError, "invalid_family_template"):
                self.call(self.parent, "POST", route, dict(template="trip", portrait=1, theme="trip",
                    language="zh-Hans", pageCount=16, requestId=core.new_id(), character="小桃",
                    moonEdition=True, voiceRevisionId=vid, referenceVersion=5, layers=["body1", "hat2", "feet0", "turtle"]))
            plan = self.call(self.parent, "POST", route, dict(template="trip", portrait=1, theme="trip",
                language="zh-Hans", pageCount=10, requestId=core.new_id(), character="小桃",
                moonEdition=True, voiceRevisionId=vid, referenceVersion=5, layers=["body1", "hat2", "feet0", "turtle"]))
            read_along_story.plan_worker(self.db)
            route += "/" + plan["id"]
            pages = self.call(self.parent, "GET", route)["pages"]
            self.assertEqual(len(pages), 10)
            self.assertIn("小桃", pages[0])
            self.assertIn("小桃摸摸耳朵", pages[4])
            self.assertIn("小、宝、贝", pages[4])
            for leaked in ("小、嫩、芽", "小、桃、花", "小、月、亮"):
                self.assertNotIn(leaked, "".join(pages))
            self.assertIn("小桃翻出深蓝色的纸", pages[6])
            self.assertIn("家的方向", pages[7])
            self.assertNotIn("她", pages[7])
            self.assertIn("小桃", pages[8])
            self.assertIn("托起手心", pages[8])
            self.assertIn("啵！", pages[8])
            self.assertIn("小桃", pages[9])
            started = self.call(self.parent, "POST", route + "/confirm", {"pages": pages})
            self.assertEqual(read_along_entitlements.snapshot(self.db, self.parent["familyId"])["storiesReserved"], 1)
            path = "/" + started["storyId"]
            for _ in range(2):
                read_along_story.worker(self.db)
            self.request("POST", path + "/approve", self.review(path))
            for _ in range(10):
                read_along_story.worker(self.db)
            self.assertEqual(self.request("GET", path)["art"], list(range(1, 11)))
            approval = {**self.review(path), "confirm": True, "voiceRevisionId": vid}
            for bad_pages in ([], list(range(1, 10)), [1] * 10, [True] + list(range(2, 11))):
                with self.assertRaisesRegex(core.APIError, "story_review_required"):
                    self.request("POST", path + "/publish", dict(approval, approvedPages=bad_pages))
            self.request("POST", path + "/publish", dict(approval, approvedPages=list(range(1, 11))))
            voice.worker(self.db, max_jobs=40)
            self.assertEqual(self.request("GET", path)["state"], "ready")
            self.assertEqual(read_along_entitlements.snapshot(self.db, self.parent["familyId"])["storiesUsed"], 1)

    def test_cloned_story_waits_for_timed_audio_before_ready(self):
        self.owner = core.provision(self.db, role="adult", family=self.parent["familyId"], adult=True)
        self.db.commit()
        self.call = lambda actor, method, path, body=None: app.dispatch(
            self.db, method, "/v1" + path, body or {}, bearer=actor["token"])[1]
        self.media = Path(self.db.execute("PRAGMA database_list").fetchone()[2]).parent / "media"
        with patch.dict("os.environ", {"LEVELTALES_MEDIA_ROOT": str(self.media)}):
            test_voice_queue.VoiceWorkerTests.submit_voice(self)
            voice.worker(self.db, max_jobs=20)
            self.call(self.owner, "POST", self.voice_path + "/preview")
            self.call(self.owner, "GET", self.voice_path + "/preview")
            self.call(self.owner, "POST", self.voice_path + "/activate", {"previewConfirmed": True})
            path = "/" + self.create("zh-Hans")["id"]
            self.drain()
            self.request("POST", path + "/illustrate")
            self.drain()
            job = self.request("POST", path + "/publish",
                               {**self.review(path), "confirm": True, "voiceRevisionId": self.v["voiceRevisionId"]})
            self.assertEqual(job["state"], "audio")
            voice.worker(self.db, max_jobs=20)
            self.assertEqual(self.request("GET", path)["state"], "ready")
            manifest = self.call(self.child, "GET", f"/editions/{job['editionId']}/manifest")
            self.assertEqual([page["sentenceStarts"] for page in manifest["pages"]], [[0.0]] * 8)

    def test_outline_is_free_and_confirm_is_owned_idempotent_and_uses_edits(self):
        data = {"theme": "A garden", "language": "en", "pageCount": 8, "requestId": core.new_id()}
        route = "/v1/read-along/plans"
        def request(method, path="", body=None, actor=None):
            return app.dispatch(self.db, method, route + path, body or {},
                                bearer=(actor or self.parent)["token"])[1]
        queued = request("POST", body=data)
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM read_along_story").fetchone()[0], 0)
        self.assertEqual(request("POST", body=data)["id"], queued["id"])
        self.assertTrue(read_along_story.plan_worker(self.db))
        path = "/" + queued["id"]
        draft = request("GET", path)
        with self.assertRaises(core.APIError):
            request("GET", path, actor=self.child)
        pages = draft["pages"]
        pages[0] = "A blue leaf rests in the garden."
        archived = request("POST", path + "/archive", {"pages": pages})
        self.assertEqual(archived["state"], "discarded")
        self.assertTrue(request("POST", path + "/restore")["edited"][0])
        confirmed = request("POST", path + "/confirm", {"pages": pages})
        self.assertEqual(request("POST", path + "/confirm", {"pages": pages})["storyId"], confirmed["storyId"])
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM read_along_story").fetchone()[0], 1)
        self.drain()
        self.assertEqual(self.request("GET", "/" + confirmed["storyId"])["pages"][0], pages[0])

    def test_segment_retry_reuses_only_requested_clip_and_checks_revocation(self):
        with self.db:
            self.db.execute("INSERT INTO read_along_storekit VALUES (?, ?, 1, 0)", ("fixture", self.parent["familyId"]))
        class Speaker(FakeProvider):
            def __init__(self):
                self.calls = []
                self.fail = True
            def synthesize(self, profile, text, locale, speed=1):
                self.calls.append(text)
                if self.fail:
                    self.fail = False
                    raise ProviderError("test_failure", retryable=True)
                return super().synthesize(profile, text, locale, speed)

        with self.db:
            self.owner = core.provision(self.db, role="adult", family=self.parent["familyId"], adult=True)
        self.call = lambda actor, method, path, body=None: app.dispatch(
            self.db, method, "/v1" + path, body or {}, bearer=actor["token"])[1]
        media = Path(self.db.execute("PRAGMA database_list").fetchone()[2]).parent / "media"
        with patch.dict("os.environ", {"LEVELTALES_MEDIA_ROOT": str(media)}):
            test_voice_queue.VoiceWorkerTests.submit_voice(self)
            voice.worker(self.db, max_jobs=20)
            self.call(self.owner, "POST", self.voice_path + "/preview")
            self.call(self.owner, "GET", self.voice_path + "/preview")
            self.call(self.owner, "POST", self.voice_path + "/activate", {"previewConfirmed": True})
            path = "/" + self.create("en")["id"]
            self.drain()
            self.request("POST", path + "/illustrate")
            self.drain()
            existing = self.request("GET", path)
            pages = existing["pages"]
            pages[0] = "A bird finds a blue seed. It sings softly."
            edited = self.request("POST", path + "/edit", {**self.review(path), "pages": pages, "keepArt": True})
            self.assertEqual(edited["art"], list(range(1, 9)))
            render = self.request("POST", path + "/revoice/1", {
                **self.review(path), "segment": 1, "requestId": core.new_id(), "voiceRevisionId": self.v["voiceRevisionId"]})
            clip = "/read-along/segments/" + render["id"]
            engine = Speaker()
            self.assertTrue(read_along_story.revoice_worker(self.db, provider=engine))
            self.assertEqual(self.call(self.parent, "GET", clip)["state"], "failed")
            self.call(self.parent, "POST", clip + "/retry")
            self.assertTrue(read_along_story.revoice_worker(self.db, provider=engine))
            self.assertEqual(engine.calls, ["It sings softly."] * 2)
            self.assertTrue(self.call(self.parent, "GET", clip + "/listen").startswith(b"RIFF"))
            with self.assertRaises(core.APIError):
                self.call(self.child, "GET", clip + "/listen")
            job = self.request("POST", path + "/publish",
                               {**self.review(path), "confirm": True, "voiceRevisionId": self.v["voiceRevisionId"]})
            engine.calls.clear()
            voice.worker(self.db, provider=engine, max_jobs=20)
            self.assertEqual(self.request("GET", path)["state"], "ready")
            self.assertEqual(len(engine.calls), 8)
            self.assertNotIn("It sings softly.", engine.calls)
            plan = self.call(self.parent, "POST", "/read-along/plans", {
                "theme": "A leaf", "language": "en", "pageCount": 6,
                "requestId": core.new_id(), "voiceRevisionId": self.v["voiceRevisionId"],
            })
            self.assertTrue(read_along_story.plan_worker(self.db))
            saved = self.call(self.parent, "GET", "/read-along/plans/" + plan["id"])
            started = self.call(self.parent, "POST", "/read-along/plans/" + plan["id"] + "/confirm",
                                {"pages": saved["pages"]})
            self.drain()
            planned_path = "/" + started["storyId"]
            self.assertEqual(self.request("GET", planned_path)["state"], "review_art")
            self.assertIsNone(self.request("GET", planned_path)["bookId"])
            engine.calls.clear()
            self.assertFalse(read_along_story.revoice_worker(self.db, provider=engine))
            self.assertEqual(engine.calls, [])
            self.request("POST", planned_path + "/publish",
                         {**self.review(planned_path), "confirm": True, "voiceRevisionId": self.v["voiceRevisionId"]})
            voice.worker(self.db, provider=engine, max_jobs=20)
            self.assertEqual(self.request("GET", planned_path)["state"], "ready")
            self.assertEqual(len(engine.calls), 6)
            self.call(self.owner, "POST", "/voice-consents/" + self.consent + "/revoke")
            with self.assertRaises(core.APIError):
                self.call(self.parent, "GET", clip + "/listen")
            self.assertTrue(job["editionId"])

    def test_whole_story_restart_is_idempotent_and_limited_to_three(self):
        path = "/" + self.create("en")["id"]
        for left in (2, 1, 0):
            self.drain()
            request = {"requestId": core.new_id()}
            for _ in range(2):
                self.assertEqual(self.request("POST", path + "/restart", request)["restartsRemaining"], left)
        self.drain()
        with self.assertRaisesRegex(core.APIError, "story_restart_limit"):
            self.request("POST", path + "/restart", {"requestId": core.new_id()})
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM read_along_story").fetchone()[0], 1)

    def test_age_band_is_consistent_from_story_request_through_publication(self):
        body = {"theme": "A garden", "language": "en", "ageBand": "48-71", "pageCount": 8, "requestId": core.new_id()}
        with self.assertRaisesRegex(core.APIError, "invalid_story_format"):
            self.request("POST", body={**body, "ageBand": "unknown"})
        path = "/" + self.request("POST", body=body)["id"]
        self.drain()
        self.request("POST", path + "/illustrate")
        self.drain()
        done = self.request("POST", path + "/publish", {**self.review(path), "confirm": True})
        self.assertEqual(done["brief"]["ageBand"], "48-71")
        row = self.db.execute("SELECT age_band FROM book_version WHERE id=?", (done["versionId"],)).fetchone()
        self.assertEqual(row[0], "48-71")

    def test_model_content_rejected_before_review(self):
        class Unsafe(MockStoryProvider):
            def write(self, brief):
                book = super().write(brief)
                book["pages"][0] = "The rabbit uses a gun."
                return book

        path = "/" + self.create("en")["id"]
        self.drain(Unsafe())
        result = self.request("GET", path)
        self.assertEqual(result["state"], "failed")
        self.assertEqual(result["pages"], [])
        self.assertEqual(result["error"], "content_safety_rejected")

    def reviewed_story(self):
        path = "/" + self.create("en")["id"]
        self.drain()
        self.request("POST", path + "/illustrate")
        self.drain()
        return path

    def test_stale_review_cannot_publish_after_another_editor_changes_text(self):
        path = self.reviewed_story()
        draft = self.request("GET", path)
        old = {"reviewKey": draft["reviewKey"], "confirm": True}
        draft["pages"][0] = "A bear waves."
        new = self.request("POST", path + "/edit", {**old, "pages": draft["pages"], "keepArt": True})
        for body in [old, {"confirm": True}]:
            with self.assertRaisesRegex(core.APIError, "story_review_changed"):
                self.request("POST", path + "/publish", body)
        self.assertIsNone(self.request("GET", path)["bookId"])
        self.assertEqual(self.request("POST", path + "/publish",
                                      {"confirm": True, "reviewKey": new["reviewKey"]})["state"], "ready")

    def test_redraw_preserves_original_until_choice_and_keeps_slot_on_failure(self):
        class FailedDraw(MockStoryProvider):
            def draw(self, anchor, text):
                raise core.APIError(503, "story_provider_unavailable")

        path = self.reviewed_story()
        old = self.request("GET", path + "/art/3")
        self.request("POST", path + "/redraw/3", self.review(path))
        self.drain(FailedDraw())
        self.assertEqual(self.request("GET", path)["state"], "review_art")
        self.assertEqual(self.request("GET", path + "/art/3"), old)
        self.assertEqual(read_along_entitlements.snapshot(self.db, self.parent["familyId"])["storiesReserved"], 1)
        for choice in ("keep", "accept"):
            self.request("POST", path + "/redraw/3", self.review(path))
            self.drain()
            self.assertEqual(self.request("GET", path)["candidatePage"], 3)
            with self.assertRaisesRegex(core.APIError, "story_choose_art"):
                self.request("POST", path + "/publish", {**self.review(path), "confirm": True})
            self.request("POST", path + "/" + choice + "/3", self.review(path))
            self.assertIsNone(self.request("GET", path)["candidatePage"])

    def test_delete_requires_confirmation_erases_content_and_blocks_old_restores(self):
        path = self.reviewed_story()
        review = self.review(path)
        ready = self.request("POST", path + "/publish", {**review, "confirm": True})
        with self.assertRaises(core.APIError):
            self.request("POST", path + "/remove", review)
        self.assertTrue(self.request("POST", path + "/remove", {**review, "confirm": True})["removed"])
        for suffix in ("", "/art/1"):
            with self.assertRaises(core.APIError):
                self.request("GET", path + suffix)
        self.assertFalse(self.request("GET")["items"])
        removed = app.dispatch(self.db, "GET", "/v1/read-along/removed", {}, bearer=self.parent["token"])[1]
        self.assertEqual(removed["versions"], [ready["versionId"]])
        self.assertFalse(self.db.execute("SELECT 1 FROM read_along_art").fetchone())
        self.assertIsNone(self.db.execute("SELECT pages FROM read_along_story").fetchone()[0])
        self.assertEqual(read_along_entitlements.snapshot(self.db, self.parent["familyId"])["storiesUsed"], 1)

    def test_private_restore_summary_omits_body_and_detail_identifies_corrupt_pages(self):
        import hashlib
        import base64
        path = self.reviewed_story()
        def summary(actor):
            return app.dispatch(self.db, "GET", "/v1/read-along/archive/summary/0", {}, bearer=actor["token"])[1]
        self.assertFalse(summary(self.parent)["items"])
        self.request("POST", path + "/publish", {**self.review(path), "confirm": True})
        entry, = summary(self.parent)["items"]
        self.assertEqual(entry["pageCount"], 8)
        self.assertNotIn("pages", entry)
        self.assertNotIn("brief", entry)
        full = self.request("GET", path)
        self.assertEqual(entry["reviewKey"], full["reviewKey"])
        self.assertEqual(len(full["artDigests"]), 8)
        cover = base64.b64decode(self.request("GET", path + "/art/1")["image"])
        self.assertEqual(full["artDigests"][0], hashlib.sha256(cover).hexdigest())
        with self.db:
            outsider = core.provision(self.db, role="parent", adult=True)
        self.assertFalse(summary(outsider)["items"])
        with self.assertRaises(core.APIError):
            summary(self.child)
        self.request("POST", path + "/remove", {"confirm": True, **self.review(path)})
        self.assertFalse(summary(self.parent)["items"])

    def test_restore_pages_owned_published_books_without_recharging(self):
        path = self.reviewed_story()
        self.request("POST", path + "/publish", {**self.review(path), "confirm": True})
        with self.db:
            outsider = core.provision(self.db, role="parent", adult=True)
            row = dict(self.db.execute("SELECT * FROM read_along_story").fetchone())
            for _ in range(21):
                row.update(id=core.new_id(), request=core.new_id(), version=core.new_id())
                self.db.execute("INSERT INTO read_along_story VALUES (" + ",".join("?" for _ in row) + ")", tuple(row.values()))
        def restore(actor, cursor=0):
            return app.dispatch(self.db, "GET", "/v1/read-along/archive/" + str(cursor), {},
                                bearer=actor["token"])[1]
        summaries = app.dispatch(self.db, "GET", "/v1/read-along/archive/summary/0", {},
                                 bearer=self.parent["token"])[1]
        self.assertEqual(len(summaries["items"]), 20)
        self.assertIsNotNone(summaries["next"])
        first = restore(self.parent)
        second = restore(self.parent, first["next"])
        self.assertEqual(len(first["items"]), 20)
        self.assertEqual(len(second["items"]), 2)
        self.assertEqual(second["items"][-1]["id"], path[1:])
        self.assertIsNone(second["next"])
        self.assertFalse(restore(outsider)["items"])
        with self.assertRaises(core.APIError):
            restore(self.child)

    def test_keep_art_text_edit_flags_edited_pages_for_review(self):
        path = self.reviewed_story()
        story_id = path[1:]
        with self.db:
            for page in range(1, 9):
                self.db.execute("INSERT OR REPLACE INTO story_art_review VALUES (?,?,0,'')", (story_id, page))
        before = self.request("GET", path)
        self.assertEqual(before["reviewNotes"], {})
        self.assertEqual(before["focusPages"], [])
        pages = list(before["pages"])
        pages[1] = "A tiny fox jumps over a blue stream."
        pages[4] = "The fox waves under the warm lantern."
        edited = self.request("POST", path + "/edit", {
            "reviewKey": before["reviewKey"], "pages": pages, "keepArt": True,
        })
        self.assertEqual(edited["state"], "review_art")
        self.assertEqual(edited["art"], list(range(1, 9)))
        self.assertEqual(edited["reviewNotes"], {"2": "text_edited", "5": "text_edited"})
        self.assertEqual(edited["focusPages"], [2, 5])
        with self.assertRaisesRegex(core.APIError, "story_review_required"):
            self.request("POST", path + "/publish", {
                "reviewKey": edited["reviewKey"], "confirm": True, "focusPages": [],
            })
        published = self.request("POST", path + "/publish", {
            "reviewKey": edited["reviewKey"], "confirm": True, "focusPages": [2, 5],
        })
        self.assertEqual(published["state"], "ready")

    def test_suspense_punctuation_allowed_for_non_bundled_stories(self):
        zh_pages = [
            "门后传来沙沙声……",
            "小芽推开门——",
            "“三，二……”",
            "“呼——”",
            "一座白山，两座白山……等等，右边的隧道堵住了！",
            "大家屏住呼吸……",
            "小恐龙跳了出来！",
            "今晚也晚安啦。",
        ]
        zh_brief = {"language": "zh-Hans", "ageBand": "0-23", "pageCount": 8}
        title, texts = read_along_story._validate_text(zh_pages, zh_brief, "悬念绘本")
        self.assertEqual(title, "悬念绘本")
        self.assertEqual(texts, zh_pages)

        en_pages = [
            "A soft knock came from the door...",
            "She peeked inside—",
            "\"Three, two...\"",
            "\"Whoosh—\"",
            "One star, two stars... wait, where is the moon?",
            "Everyone held a breath...",
            "Out popped Little Turtle!",
            "Good night, sweet friend.",
        ]
        en_brief = {"language": "en", "ageBand": "24-47", "pageCount": 8}
        _, en_texts = read_along_story._validate_text(en_pages, en_brief, "Page Turn")
        self.assertEqual(en_texts, en_pages)

        for bad in ("小兔跑到一半", "Unfinished line", "Just a hyphen-"):
            with self.subTest(bad=bad):
                with self.assertRaisesRegex(core.APIError, "incomplete_sentence"):
                    core._normalize_book({
                        "title": "Bad", "language": "zh-Hans" if bad.startswith("小") else "en",
                        "ageBand": "24-47", "pages": [{"text": bad}],
                    })

    def test_outline_plan_persists_and_exposes_parent_hook_and_refrain_compatibly(self):
        route = "/v1/read-along/plans"

        def call(method, path="", body=None):
            return app.dispatch(self.db, method, route + path, body or {}, bearer=self.parent["token"])[1]

        # 1. Fixture template plan exposes parentHook & refrain after plan_worker and stays idempotent on POST retry.
        req_id = core.new_id()
        payload = {"template": "brush", "portrait": 0, "theme": "brush", "language": "zh-Hans",
                   "pageCount": 8, "requestId": req_id}
        queued = call("POST", body=payload)
        self.assertNotIn("parentHook", queued)
        self.assertNotIn("refrain", queued)
        self.assertTrue(read_along_story.plan_worker(self.db))
        draft = call("GET", "/" + queued["id"])
        self.assertEqual(draft["state"], "draft")
        self.assertEqual(draft["title"], "谁把火车停住了？")
        self.assertEqual(draft["brief"]["title"], "谁把火车停住了？")
        self.assertIn("最里面那颗牙", draft["parentHook"])
        self.assertIn("嘟嘟嘟", draft["refrain"])
        self.assertEqual(draft["brief"]["parentHook"], draft["parentHook"])
        self.assertEqual(draft["brief"]["refrain"], draft["refrain"])
        listed = call("GET")["items"]
        self.assertEqual(listed[0]["title"], draft["title"])
        self.assertEqual(listed[0]["parentHook"], draft["parentHook"])
        self.assertEqual(listed[0]["refrain"], draft["refrain"])
        retried = call("POST", body=payload)
        self.assertEqual(retried["id"], queued["id"])
        self.assertEqual(retried["title"], draft["title"])
        self.assertEqual(retried["parentHook"], draft["parentHook"])

        # 2. Non-template / legacy plan without title/parentHook/refrain omits all three fields cleanly.
        legacy = call("POST", body={"theme": "A garden", "language": "en", "pageCount": 8, "requestId": core.new_id()})
        self.assertTrue(read_along_story.plan_worker(self.db))
        legacy_draft = call("GET", "/" + legacy["id"])
        self.assertNotIn("title", legacy_draft)
        self.assertNotIn("parentHook", legacy_draft)
        self.assertNotIn("refrain", legacy_draft)

        # 3. Dict-returning custom provider also passes through title, parentHook & refrain safely.
        class DictOutlineProvider(MockStoryProvider):
            def outline(self, brief):
                return {
                    "title": "拖鞋失踪案",
                    "parentHook": "用一只藏起来的拖鞋化解离别小情绪，孩子最爱对着月亮传悄悄话。",
                    "refrain": "捂住小耳朵——月亮传晚安！",
                    "pages": [f"第{i}页，月亮眨眨眼。" for i in range(1, 9)],
                }

        custom = call("POST", body={"template": "trip", "portrait": 1, "theme": "trip", "language": "zh-Hans",
                                    "pageCount": 8, "requestId": core.new_id()})
        self.assertTrue(read_along_story.plan_worker(self.db, provider=DictOutlineProvider()))
        custom_draft = call("GET", "/" + custom["id"])
        self.assertEqual(custom_draft["title"], "拖鞋失踪案")
        self.assertEqual(custom_draft["brief"]["title"], "拖鞋失踪案")
        self.assertEqual(custom_draft["parentHook"], "用一只藏起来的拖鞋化解离别小情绪，孩子最爱对着月亮传悄悄话。")
        self.assertEqual(custom_draft["refrain"], "捂住小耳朵——月亮传晚安！")

        # 4. Unsafe parentHook is rejected before saving draft.
        class UnsafeHookProvider(MockStoryProvider):
            def outline(self, brief):
                return {
                    "parentHook": "再哭妈妈就不要你了，快点听话睡觉。",
                    "pages": [f"第{i}页。" for i in range(1, 9)],
                }

        bad = call("POST", body={"template": "sleep", "portrait": 0, "theme": "sleep", "language": "zh-Hans",
                                 "pageCount": 8, "requestId": core.new_id()})
        self.assertTrue(read_along_story.plan_worker(self.db, provider=UnsafeHookProvider()))
        failed = call("GET", "/" + bad["id"])
        self.assertEqual(failed["state"], "failed")
        self.assertEqual(failed["error"], "content_safety_rejected")

    def test_six_and_ten_page_custom_stories_charge_one_credit_and_publish(self):
        with self.db:
            self.db.execute("INSERT INTO read_along_storekit VALUES (?,?,0,0)", ("paid", self.parent["familyId"]))
        route = "/v1/read-along/plans"

        def plan_call(method, path="", body=None):
            return app.dispatch(self.db, method, route + path, body or {}, bearer=self.parent["token"])[1]

        for bad_count in (4, 7, 9, 14, 18):
            with self.assertRaisesRegex(core.APIError, "invalid_story_format"):
                plan_call("POST", body={"template": "brush", "portrait": 0, "theme": "brush",
                                        "language": "zh-Hans", "pageCount": bad_count, "requestId": core.new_id()})

        with patch.dict("os.environ", {"LEVELTALES_PAID_STORIES": "5"}):
            used = 0
            for count, template, lang, extra in (
                (6, "brush", "zh-Hans", {"portrait": 0, "companion": "bear", "interests": ["恐龙"], "ageBand": "0-23"}),
                (10, "school", "en", {"portrait": 1, "companion": "turtle", "interests": ["太空", "彩虹"], "ageBand": "24-47"}),
                (10, None, "zh-Hans", {"ageBand": "24-47"}),
            ):
                payload = {"theme": template or "晚安散步", "language": lang, "pageCount": count,
                           "requestId": core.new_id(), **extra}
                if template:
                    payload["template"] = template
                queued = plan_call("POST", body=payload)
                self.assertTrue(read_along_story.plan_worker(self.db))
                draft = plan_call("GET", "/" + queued["id"])
                self.assertEqual(draft["state"], "draft")
                self.assertEqual(len(draft["pages"]), count)
                confirmed = plan_call("POST", "/" + queued["id"] + "/confirm", {"pages": draft["pages"]})
                snap = read_along_entitlements.snapshot(self.db, self.parent["familyId"])
                self.assertEqual((snap["storiesUsed"], snap["storiesReserved"]), (used, 1))
                story_path = "/" + confirmed["storyId"]
                self.drain()
                if template:
                    sample = self.request("GET", story_path)
                    self.assertEqual((sample["state"], sample["art"]), ("sample", [1]))
                    self.request("POST", story_path + "/approve", {"reviewKey": sample["reviewKey"]})
                    self.drain()
                reviewed = self.request("GET", story_path)
                self.assertEqual(reviewed["state"], "review_art")
                self.assertEqual(len(reviewed["pages"]), count)
                self.assertEqual(reviewed["art"], list(range(1, count + 1)))
                published = self.request("POST", story_path + "/publish",
                                         {"reviewKey": reviewed["reviewKey"], "confirm": True})
                self.assertEqual(published["state"], "ready")
                used += 1
                snap_after = read_along_entitlements.snapshot(self.db, self.parent["familyId"])
                self.assertEqual((snap_after["storiesUsed"], snap_after["storiesReserved"]), (used, 0))

            summaries = app.dispatch(self.db, "GET", "/v1/read-along/archive/summary/0", {},
                                     bearer=self.parent["token"])[1]["items"]
            self.assertEqual([item["pageCount"] for item in summaries], [10, 10, 6])

    def test_outline_title_safety_and_reuse_during_story_writing(self):
        route = "/v1/read-along/plans"

        def plan_call(method, path="", body=None):
            return app.dispatch(self.db, method, route + path, body or {}, bearer=self.parent["token"])[1]

        # 1. Unsafe outline title is rejected before saving draft.
        class UnsafeTitleProvider(MockStoryProvider):
            def outline(self, brief):
                return {
                    "title": "再哭妈妈就不要你了",
                    "pages": [f"第{i}页，月亮眨眨眼。" for i in range(1, 9)],
                }

        bad = plan_call("POST", body={"template": "sleep", "portrait": 0, "theme": "sleep",
                                      "language": "zh-Hans", "pageCount": 8, "requestId": core.new_id()})
        self.assertTrue(read_along_story.plan_worker(self.db, provider=UnsafeTitleProvider()))
        failed = plan_call("GET", "/" + bad["id"])
        self.assertEqual(failed["state"], "failed")
        self.assertEqual(failed["error"], "content_safety_rejected")
        self.assertNotIn("title", failed)

        # 2. Confirmed outline suspense title is reused when write() returns blank or stiff theme name.
        with self.db:
            self.db.execute("INSERT INTO read_along_storekit VALUES (?,?,0,0)", ("paid", self.parent["familyId"]))

        class SuspenseOutlineAndGenericWriteProvider(MockStoryProvider):
            def __init__(self, returned_title):
                self.returned_title = returned_title

            def outline(self, brief):
                return {
                    "title": "拖鞋藏进纸箱飞船啦！",
                    "parentHook": "把不肯收拾变成纸箱飞船大搜救，孩子最爱抢着喊发射。",
                    "refrain": "三、二、一，发射！",
                    "pages": [f"第{i}页，飞船亮起小灯。" for i in range(1, 9)],
                }

            def write(self, brief):
                return {
                    "title": self.returned_title,
                    "anchor": "小芽",
                    "pages": brief["outline"],
                }

        with patch.dict("os.environ", {"LEVELTALES_PAID_STORIES": "5"}):
            for stiff_title in ("", "闭嘴不肯刷牙", "brush"):
                provider = SuspenseOutlineAndGenericWriteProvider(stiff_title)
                req_id = core.new_id()
                body = {"template": "brush", "portrait": 0, "theme": "brush",
                        "language": "zh-Hans", "pageCount": 8, "requestId": req_id}
                plan = plan_call("POST", body=body)
                self.assertTrue(read_along_story.plan_worker(self.db, provider=provider))
                draft = plan_call("GET", "/" + plan["id"])
                self.assertEqual(draft["title"], "拖鞋藏进纸箱飞船啦！")
                # POST retry with same requestId stays idempotent even after brief["title"] is stored.
                retried = plan_call("POST", body=body)
                self.assertEqual(retried["id"], plan["id"])
                self.assertEqual(retried["title"], "拖鞋藏进纸箱飞船啦！")
                confirmed = plan_call("POST", "/" + plan["id"] + "/confirm", {"pages": draft["pages"]})
                story_path = "/" + confirmed["storyId"]
                self.assertTrue(read_along_story.worker(self.db, provider=provider))
                story = self.request("GET", story_path)
                self.assertEqual(story["title"], "拖鞋藏进纸箱飞船啦！")
                self.assertEqual(story["refrain"], "三、二、一，发射！")
                self.db.execute("UPDATE read_along_story SET state='removed' WHERE id=?", (confirmed["storyId"],))
                self.db.commit()

    def test_twist_style_whitelist_on_create_and_regenerate(self):
        route = "/v1/read-along/plans"

        def plan_call(method, path="", body=None):
            return app.dispatch(self.db, method, route + path, body or {}, bearer=self.parent["token"])[1]

        base = {"template": "share", "portrait": 0, "theme": "share", "language": "zh-Hans", "pageCount": 8}
        for bad_twist in ("chaotic", "admin", 123, True):
            with self.assertRaisesRegex(core.APIError, "invalid_story_format"):
                plan_call("POST", body={**base, "twistStyle": bad_twist, "requestId": core.new_id()})

        seen_twists = []

        class CaptureTwistProvider(MockStoryProvider):
            def outline(self, brief):
                seen_twists.append(brief.get("twistStyle"))
                return super().outline(brief)

        req_id = core.new_id()
        create_body = {**base, "twistStyle": "companion_oops", "requestId": req_id}
        created = plan_call("POST", body=create_body)
        self.assertEqual(created["brief"]["twistStyle"], "companion_oops")
        # Idempotent retry with matching twistStyle succeeds; mismatched twistStyle conflicts.
        self.assertEqual(plan_call("POST", body=create_body)["id"], created["id"])
        with self.assertRaisesRegex(core.APIError, "idempotency_conflict"):
            plan_call("POST", body={**base, "twistStyle": "kid_boss", "requestId": req_id})

        self.assertTrue(read_along_story.plan_worker(self.db, provider=CaptureTwistProvider()))
        self.assertEqual(seen_twists[-1], "companion_oops")

        # Regenerate rejects invalid twistStyle, accepts kid_boss, and allows clearing via "".
        with self.assertRaisesRegex(core.APIError, "invalid_story_format"):
            plan_call("POST", "/" + created["id"] + "/regenerate", {"twistStyle": "unknown"})
        regen = plan_call("POST", "/" + created["id"] + "/regenerate", {"twistStyle": "kid_boss"})
        self.assertEqual(regen["brief"]["twistStyle"], "kid_boss")
        self.assertTrue(read_along_story.plan_worker(self.db, provider=CaptureTwistProvider()))
        self.assertEqual(seen_twists[-1], "kid_boss")

        cleared = plan_call("POST", "/" + created["id"] + "/regenerate", {"twistStyle": ""})
        self.assertNotIn("twistStyle", cleared["brief"])
        self.assertTrue(read_along_story.plan_worker(self.db, provider=CaptureTwistProvider()))
        self.assertIsNone(seen_twists[-1])

    def test_published_story_persists_and_exposes_interaction_cues_and_refrain_compatibly(self):
        with self.db:
            self.db.execute("INSERT INTO read_along_storekit VALUES (?,?,0,0)", ("paid", self.parent["familyId"]))

        cues = [f"第{i}页动作：快和孩子一起吹一口气！" for i in range(1, 9)]
        refrain = "三、二、一，发射！飞过三颗星就换船长！"

        class InteractiveProvider(MockStoryProvider):
            def write(self, brief):
                return {
                    "title": "船长，往哪儿开？",
                    "anchor": "小芽与小乌龟",
                    "refrain": refrain,
                    "pages": [
                        {
                            "text": f"第{i}页，纸箱飞船准备起飞！" if i < 8 else "第8页，两人画好了西瓜星！",
                            "visualAction": f"中景镜头，第{i}页小芽坐在纸箱飞船里挥手",
                            "interactionCue": cues[i - 1],
                        }
                        for i in range(1, 9)
                    ],
                }

        with patch.dict("os.environ", {"LEVELTALES_PAID_STORIES": "5"}):
            # 1. Story with interactionCues & refrain retains and exposes them after publish (even with scene update).
            plan = app.dispatch(self.db, "POST", "/v1/read-along/plans", {
                "template": "share", "portrait": 0, "theme": "share", "language": "zh-Hans",
                "pageCount": 8, "requestId": core.new_id(),
            }, bearer=self.parent["token"])[1]
            self.assertTrue(read_along_story.plan_worker(self.db))
            draft = app.dispatch(self.db, "GET", "/v1/read-along/plans/" + plan["id"], {},
                                 bearer=self.parent["token"])[1]
            confirmed = app.dispatch(self.db, "POST", "/v1/read-along/plans/" + plan["id"] + "/confirm",
                                     {"pages": draft["pages"]}, bearer=self.parent["token"])[1]
            story_path = "/" + confirmed["storyId"]
            provider = InteractiveProvider()
            for _ in range(3):
                if not read_along_story.worker(self.db, provider=provider):
                    break
            sample = self.request("GET", story_path)
            self.assertEqual(sample["state"], "sample")
            self.request("POST", story_path + "/approve", {"reviewKey": sample["reviewKey"]})
            self.drain(provider)
            reviewed = self.request("GET", story_path)
            published = self.request("POST", story_path + "/publish", {
                "reviewKey": reviewed["reviewKey"], "confirm": True, "scene": "bedtime",
            })
            self.assertEqual(published["state"], "ready")
            self.assertEqual(published["pages"], [f"第{i}页，纸箱飞船准备起飞！" if i < 8 else "第8页，两人画好了西瓜星！" for i in range(1, 9)])
            self.assertEqual(published["interactionCues"], cues)
            self.assertEqual(published["refrain"], refrain)
            self.assertEqual(published["brief"]["interactionCues"], cues)
            self.assertEqual(published["brief"]["refrain"], refrain)

            detail = self.request("GET", story_path)
            self.assertEqual(detail["interactionCues"], cues)
            self.assertEqual(detail["refrain"], refrain)
            listed = self.request("GET")["items"]
            self.assertEqual(listed[0]["interactionCues"], cues)
            self.assertEqual(listed[0]["refrain"], refrain)
            archived = app.dispatch(self.db, "GET", "/v1/read-along/archive/0", {},
                                    bearer=self.parent["token"])[1]["items"]
            self.assertEqual(archived[0]["interactionCues"], cues)
            self.assertEqual(archived[0]["refrain"], refrain)

            # 2. Legacy story without interactionCues or refrain omits both top-level keys cleanly.
            legacy_path = self.reviewed_story()
            legacy_pub = self.request("POST", legacy_path + "/publish",
                                      {**self.review(legacy_path), "confirm": True})
            self.assertNotIn("interactionCues", legacy_pub)
            self.assertNotIn("refrain", legacy_pub)
            legacy_detail = self.request("GET", legacy_path)
            self.assertNotIn("interactionCues", legacy_detail)
            self.assertNotIn("refrain", legacy_detail)

            # 3. Unsafe interactionCue is rejected before saving.
            class UnsafeCueProvider(MockStoryProvider):
                def write(self, brief):
                    book = super().write(brief)
                    book["pages"] = [
                        {"text": text, "interactionCue": "再哭妈妈就不要你了！" if idx == 0 else ""}
                        for idx, text in enumerate(book["pages"])
                    ]
                    return book

            unsafe_path = "/" + self.create("zh-Hans")["id"]
            self.drain(UnsafeCueProvider())
            failed = self.request("GET", unsafe_path)
            self.assertEqual(failed["state"], "failed")
            self.assertEqual(failed["error"], "content_safety_rejected")
