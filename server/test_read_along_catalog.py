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
