import hashlib
import json
from collections import Counter
from pathlib import Path
from unittest import TestCase


class CatalogTests(TestCase):
    def test_long_bedtime_story_has_complete_text_and_art_without_fake_audio(self):
        root = Path(__file__).resolve().parents[1]
        books = json.loads((root / "seed/read_along.json").read_text())
        self.assertEqual(len({book["versionID"] for book in books}), 11)
        long, = [book for book in books if book.get("longBedtime")]
        self.assertEqual(len(long["pages"]), 12)
        self.assertGreater(sum(len("".join(page["sentences"])) for page in long["pages"]), 1000)
        other_art = {page["art"] for book in books if book is not long for page in book["pages"]}
        illustrations = set()
        for page in long["pages"]:
            self.assertNotIn(page["art"], other_art)
            art = (root / "LevelTales/ReadAlongMedia" / page["art"]).read_bytes()
            self.assertTrue(art.startswith(b"\xff\xd8") and art.endswith(b"\xff\xd9"))
            self.assertNotIn(hashlib.sha256(art).digest(), illustrations)
            illustrations.add(hashlib.sha256(art).digest())
            self.assertTrue(all(s.endswith("。") for s in page["sentences"]))
            self.assertFalse(page["starts"] or page["audio"])

    def test_bundled_resources_cover_ten_complete_original_books(self):
        root = Path(__file__).resolve().parents[1]
        books = json.loads((root / "seed/read_along.json").read_text())
        books = [book for book in books if not book.get("longBedtime")]
        self.assertEqual(Counter(book["language"] for book in books), {"en-US": 5, "zh-CN": 5})
        self.assertEqual(len({book["versionID"] for book in books}), 10)
        self.assertEqual({book["ageBand"] for book in books}, {"0–3", "3–6"})
        project = (root / "LevelTales.xcodeproj/project.pbxproj").read_text()
        for name in ("ReadAlongMedia in Resources", "read_along.json in Resources"):
            self.assertIn(name, project)
        for book in books:
            self.assertEqual(len(book["pages"]), 10)
            self.assertEqual(book["source"], "小芽英语原创")
            for page in book["pages"]:
                self.assertEqual(len(page["sentences"]), len(page["starts"]))
                self.assertEqual(page["starts"][0], 0)
                self.assertGreater(page["duration"], page["starts"][-1])
                self.assertTrue(all(a < b for a, b in zip(page["starts"], page["starts"][1:])))
                art = (root / "LevelTales/ReadAlongMedia" / page["art"]).read_bytes()
                audio = (root / "LevelTales/ReadAlongMedia" / page["audio"]).read_bytes()
                self.assertTrue(art.startswith(b"\xff\xd8") and art.endswith(b"\xff\xd9"))
                self.assertGreater(len(audio), 1000)
                self.assertEqual(audio[4:8], b"ftyp")

    def test_open_recordings_have_attribution_and_do_not_use_system_rendering(self):
        from server import core, read_along_narration

        media = Path(__file__).resolve().parents[1] / "LevelTales/ReadAlongMedia"
        credits = (media / "Storybooks/CREDITS.md").read_text()
        self.assertIn("https://creativecommons.org/licenses/by/3.0/", credits)
        recorded = [b for b in core.read_along_books() if "reader" in b]
        self.assertEqual(Counter((b["language"], b["storyCode"]) for b in recorded),
                         Counter((lang, code) for lang in ("zh-CN", "en-US") for code in ("0004", "0008")))
        for book in recorded:
            self.assertNotIn(book["versionID"], read_along_narration.books())
            self.assertIn(book["reader"], book["source"])
            self.assertIn(book["source"], credits)
            self.assertEqual(len(book["pages"]), 8)
            for page in book["pages"]:
                self.assertEqual(hashlib.sha256((media / page["audio"]).read_bytes()).hexdigest(), page["sha256"])
                self.assertTrue((media / page["art"]).read_bytes().startswith(b"\xff\xd8"))
                self.assertEqual(len(page["starts"]), len(page["sentences"]))
                self.assertLess(page["starts"][-1], page["duration"])

    def test_seed_keeps_open_recording_licenses_separate_from_originals(self):
        from contextlib import closing
        from server import app, core

        with closing(core.connect(":memory:")) as db:
            app.install(db)
            core.seed_read_along(db)
            core.seed_read_along(db)
            records = db.execute("SELECT b.current_version_id, l.holder, l.source FROM book b "
                                 "JOIN license l ON b.license_id = l.id WHERE l.source LIKE 'African Storybook%'").fetchall()
            self.assertEqual(len(records), 4)
            for version, holder, source in records:
                original = next(b for b in core.read_along_books() if b["versionID"] == version)
                self.assertEqual(holder, original["source"])
                self.assertIn("CC BY 3.0", source)

    def test_goat_story_pauses_and_cues_match_the_edited_recordings(self):
        from array import array
        import shutil
        import subprocess

        if not shutil.which("ffmpeg"):
            self.skipTest("ffmpeg is required to decode the narration")
        root = Path(__file__).resolve().parents[1]
        media = root / "LevelTales/ReadAlongMedia"
        entries = json.loads((media / "Storybooks/stories.json").read_text())
        rate = 16000
        frame = rate // 100

        def decode(path):
            data = subprocess.check_output([
                "ffmpeg", "-v", "error", "-xerror", "-i", str(path),
                "-ar", str(rate), "-ac", "1", "-f", "s16le", "-",
            ])
            return array("h", data)

        def quiet_frames(pcm):
            # Count 10 ms windows below -42 dBFS, starting at a page boundary.
            threshold = frame * (32768 * 10 ** (-42 / 20)) ** 2
            for i in range(len(pcm) // frame):
                if sum(x * x for x in pcm[i * frame:(i + 1) * frame]) >= threshold:
                    return i
            return len(pcm) // frame

        for book in entries:
            if book["storyCode"] != "0004":
                continue
            lang = book["language"][:2]
            tail = None
            total = 0
            for page in book["pages"]:
                samples = decode(media / page["audio"])
                total += len(samples)
                self.assertAlmostEqual(len(samples) / rate, page["duration"], delta=0.015)
                if tail is not None:
                    pause = tail + quiet_frames(samples)
                    self.assertGreaterEqual(pause, 12, page["audio"])
                    self.assertLessEqual(pause, 70, page["audio"])
                tail = quiet_frames(samples[::-1])
                for cue in page["starts"][1:]:
                    at = round(cue * rate)
                    self.assertGreaterEqual(quiet_frames(samples[:at][::-1]), 3, page["audio"])
                    self.assertLess(quiet_frames(samples[at:]), 20, page["audio"])
            preview = decode(root / f"docs/audio/goat-dog-cow-{lang}.mp3")
            self.assertAlmostEqual(len(preview) / rate, total / rate, delta=0.015)

class ClayCatalogTests(TestCase):
    def test_duckling_exception_is_limited_to_bundled_title(self):
        from server import core
        book = {"title": "The Ugly Duckling", "language": "en", "ageBand": "48-71",
                "pages": [{"text": "A little duck swam."}]}
        self.assertEqual(core._normalize_book(book, bundled=True)["title"], book["title"])
        with self.assertRaises(core.APIError):
            core._normalize_book(book)
        with self.assertRaises(core.APIError):
            core._normalize_book(dict(book, pages=[{"text": "You are ugly."}]), bundled=True)

    def test_full_length_is_reserved_for_bundled_books(self):
        from . import core
        body = dict(title="故事", ageBand="48-71", language="zh-Hans", pages=[{"text": "小兔出发了。"}] * 16)
        with self.assertRaisesRegex(core.APIError, "invalid_pages"):
            core._normalize_book(body)
        self.assertEqual(len(core._normalize_book(body, bundled=True)["pages"]), 16)
        with self.assertRaisesRegex(core.APIError, "invalid_pages"):
            core._normalize_book(dict(body, pages=body["pages"] * 2), bundled=True)

    def test_only_nine_classics_visible_but_all_revisions_retained(self):
        from contextlib import closing
        from server import app, core, classic_tracks
        with closing(core.connect(":memory:")) as db:
            app.install(db)
            core.seed_read_along(db)
            _, catalog = core._item_list(db, {"role": "parent", "family": None}, "catalog", {"limit": "50"})
            self.assertEqual({b["versionId"] for b in catalog["items"]},
                             {b["versionID"] for b in classic_tracks.catalogue()})
            self.assertEqual({b["title"] for b in classic_tracks.catalogue()},
                             {"龟兔赛跑", "三只小猪", "The Three Little Pigs", "The Tortoise and the Hare"})
            self.assertEqual(len(core.read_along_books()), 25)
