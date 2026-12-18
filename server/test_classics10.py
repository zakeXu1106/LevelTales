import runpy
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import patch, Mock
from zipfile import ZipFile

from .classic_tracks import catalogue
from .test_race_narration import fake
from . import race_narration as race


class BatchTest(TestCase):
    def test_catalogue_and_resume(self):
        run = runpy.run_path(str(race.ROOT / "scripts/classics10.py"))["run"]
        ns = run.__globals__
        sources = {b["versionID"]: b for b in catalogue()}
        expected = set(sources) - {race.REVISION, race.PIGS_REVISION}
        self.assertEqual(expected, {b["versionID"] for b in ns["BOOKS"]})
        for b in ns["BOOKS"]:
            src = sources[b["versionID"]]
            self.assertEqual(b["language"], src["language"])
            self.assertEqual(b["voices"], [race.VOICE, race.JIELIDOU])
            self.assertEqual(b["pages"], [{"sentences": p["sentences"]} for p in src["pages"]])
        with TemporaryDirectory() as tmp, patch("builtins.print"), patch("subprocess.run"):
            def encode(data, target):
                target.write_bytes(data)
                return race.sha(data)

            fetch = Mock(side_effect=fake)
            ns.update(ROOT=Path(tmp), OUTPUT=Path(tmp)/"out", encode=encode,
                      credentials=Mock(return_value="test"), live_fetch=lambda *args: fetch)
            with patch("builtins.input", return_value="n"):
                run()
                ns["credentials"].assert_not_called()
            with patch("builtins.input", return_value="y"):
                archive = run()
            self.assertEqual(fetch.call_count, 144)
            self.assertEqual(run(), archive)
            self.assertEqual(fetch.call_count, 144)
            ns["credentials"].assert_called_once()
            with ZipFile(archive) as bundle:
                self.assertEqual(len(bundle.namelist()), 164)
                self.assertTrue(all(n.startswith("LevelTales/ReadAlongMedia/Approved/") for n in bundle.namelist()))
