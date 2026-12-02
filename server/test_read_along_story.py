from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import patch

from server import app, core, read_along_story, test_voice_queue, voice
from server.story_provider import MockStoryProvider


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

    def create(self, language):
        return self.request("POST", body={"theme": "A garden", "language": language,
                                          "pageCount": 8, "requestId": core.new_id()})

    def drain(self, engine=None):
        for _ in range(30):
            if not read_along_story.worker(self.db, provider=engine):
                return
        self.fail("unfinished work")

    def test_english_and_chinese_ready_only_after_confirming_illustrations(self):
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
                self.request("POST", path + "/publish", {"confirm": True})
            story["pages"][1] = edit
            self.request("POST", path + "/edit", {"pages": story["pages"]})
            self.request("POST", path + "/illustrate")
            self.drain()
            approved = self.request("GET", path)
            self.assertEqual(approved["art"], list(range(1, 9)))
            self.assertEqual(approved["pages"][1], edit)
            self.assertIsNone(approved["bookId"])
            published = self.request("POST", path + "/publish", {"confirm": True})
            self.assertEqual(published["state"], "ready")
            self.assertEqual(self.request("POST", path + "/publish", {"confirm": True})["bookId"], published["bookId"])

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
        self.request("POST", path + "/redraw/2")
        self.drain(worker)
        self.assertEqual(self.request("GET", path + "/art/1"), first_art)
        self.assertEqual(len(worker.calls), 10)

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
                               {"confirm": True, "voiceRevisionId": self.v["voiceRevisionId"]})
            self.assertEqual(job["state"], "audio")
            voice.worker(self.db, max_jobs=20)
            self.assertEqual(self.request("GET", path)["state"], "ready")
            manifest = self.call(self.child, "GET", f"/editions/{job['editionId']}/manifest")
            self.assertEqual([page["sentenceStarts"] for page in manifest["pages"]], [[0.0]] * 8)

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
