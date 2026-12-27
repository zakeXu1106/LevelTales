from array import array
from pathlib import Path
import shutil
import tempfile
import unittest
from unittest.mock import patch
from types import SimpleNamespace
from .test_provider_cosy import MockWS

from . import race_narration as race


def fake(sentence):
    return array("h", [1200, -1200] * 6000).tobytes()


class RaceNarrationTests(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.args = (root/"cache", root/"book", root/"complete.m4a")

    def test_clay_cover_is_separate_from_shared_pages(self):
        import json
        media = race.ROOT / "LevelTales/ReadAlongMedia"
        books = json.loads((media / "Classics/stories.json").read_text())
        zh = next(b for b in books if b["versionID"] == race.REVISION)
        en = next(b for b in books if b["title"] == "The Tortoise and the Hare")
        self.assertNotIn("cover", en)
        artwork = [f"Classics/race{i}.jpg" for i in range(1, 13)]
        for book in (zh, en):
            self.assertEqual([p["art"] for p in book["pages"]], artwork)
        images = [(media / path).read_bytes() for path in [zh["cover"], *artwork]]
        self.assertEqual(len(set(images)), 13)
        self.assertTrue(all(data.startswith(b"\xff\xd8\xff") for data in images))
        audio = media / "Approved" / race.REVISION
        self.assertTrue(race.installed(audio / "book-default"))
        self.assertTrue(race.installed(audio / "book-alternate", race.JIELIDOU))

    def test_scope(self):
        self.assertEqual(len(race.pages()), 12)
        self.assertEqual(race.VOICE, "longhuhu_v3")
        self.assertEqual(race.MODEL, "cosyvoice-v3-flash")

    def test_official_wire_settings_and_pre_task_network_failure(self):
        socket = MockWS()
        with patch.dict("sys.modules", {"websocket": SimpleNamespace(create_connection=lambda *a, **k: socket)}):
            race.live_fetch("fixture")(race.pages()[0])
        params = socket.frames[0]["payload"]["parameters"]
        self.assertEqual((params["voice"], params["format"], params["sample_rate"]), ("longhuhu_v3", "pcm", 24000))
        self.assertEqual(socket.frames[1]["payload"]["input"]["text"], race.pages()[0])

        def blocked(*args, **kwargs):
            raise OSError

        with patch.dict("sys.modules", {"websocket": SimpleNamespace(create_connection=blocked)}):
            with self.assertRaises(race.ConnectionRejected):
                race.build(*self.args, race.live_fetch("fixture"))
        self.assertFalse(list(self.args[0].glob("*.pending")))

    def test_jielidou_wire_voice(self):
        socket = MockWS()
        with patch.dict("sys.modules", {"websocket": SimpleNamespace(create_connection=lambda *a, **k: socket)}):
            race.live_fetch("fixture", race.JIELIDOU)(race.pages()[0])
        self.assertEqual(socket.frames[0]["payload"]["parameters"]["voice"], "longjielidou_v3")

    @unittest.skipUnless(shutil.which("ffmpeg") or shutil.which("afconvert"), "needs AAC encoder")
    def test_two_voices_have_independent_audio_and_reusable_cache(self):
        cache, folder, full = self.args
        self.assertEqual(race.build(cache, folder, full, fake), 12)
        original = (folder / "manifest.json").read_bytes()
        alt = folder.with_name("book-alternate")
        target = full.with_name("tortoise-jielidou.m4a")
        self.assertEqual(race.build(cache, alt, target, fake, voice=race.JIELIDOU), 12)
        self.assertEqual(race.build(cache, alt, target, self.fail, voice=race.JIELIDOU), 0)
        self.assertEqual(len(list(cache.glob("*.pcm"))), 24)
        self.assertEqual((folder / "manifest.json").read_bytes(), original)
        self.assertTrue(race.installed(alt, race.JIELIDOU))
        self.assertFalse(race.installed(alt))
        self.assertTrue(target.is_file() and full.is_file())

    def test_silence_never_publishes(self):
        with self.assertRaises(ValueError):
            race.build(*self.args, lambda text: bytes(48000))
        self.assertFalse(self.args[1].exists())
        with self.assertRaises(ValueError):
            race.build(*self.args, lambda text: self.fail("retried unexpectedly"))

    @unittest.skipUnless(shutil.which("ffmpeg") or shutil.which("afconvert"), "needs AAC encoder")
    def test_no_automatic_rebill_or_partial_edition(self):
        calls = []

        def interrupt(text):
            calls.append(text)
            if len(calls) == 4:
                raise TimeoutError
            return fake(text)

        with self.assertRaises(TimeoutError):
            race.build(*self.args, interrupt)
        self.assertFalse(self.args[1].exists())
        with self.assertRaisesRegex(ValueError, "第 4 页"):
            race.build(*self.args, interrupt)
        self.assertEqual(len(calls), 4)
        self.assertEqual(race.build(*self.args, interrupt, retry_uncertain=True), 9)
        self.assertEqual(calls[4:], race.pages()[3:])
        self.assertEqual(race.build(*self.args, self.fail), 0)
        self.assertTrue(race.installed(self.args[1]))
        self.assertTrue(self.args[2].stat().st_size > 512)
        (self.args[1]/"1.m4a").write_bytes(b"invalid")
        with self.assertRaises(ValueError):
            race.build(*self.args, self.fail)


class ClassicTrackTests(unittest.TestCase):
    def test_english_variants_are_separate_and_cached(self):
        from . import classic_tracks
        books = classic_tracks.catalogue()
        self.assertEqual(len(books), 4)
        book = next(b for b in books if b["title"] == "The Three Little Pigs")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for voice in race.NAMES:
                args = (root/"cache", root/voice, root/(voice+".m4a"))
                self.assertEqual(race.build(*args, fake, voice=voice, book=book), len(book["pages"]))
                self.assertEqual(race.build(*args, self.fail, voice=voice, book=book), 0)
