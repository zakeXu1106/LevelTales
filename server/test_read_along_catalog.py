import json
from collections import Counter
from pathlib import Path
from unittest import TestCase


class CatalogTests(TestCase):
    def test_bundled_resources_cover_ten_complete_original_books(self):
        root = Path(__file__).resolve().parents[1]
        books = json.loads((root / "seed/read_along.json").read_text())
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
