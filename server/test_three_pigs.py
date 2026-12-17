import json
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import patch

from . import three_pigs as pigs
from .test_race_narration import fake


class PigsTests(TestCase):
    def setUp(self):
        root = Path(self.enterContext(TemporaryDirectory()))
        self.enterContext(patch.object(pigs, "ROOT", root / "cache"))
        self.enterContext(patch.object(pigs.race, "DEST", root / "Approved/old/default"))
        self.enterContext(patch.object(pigs.race, "FULL", root / "audio/old.m4a"))
        self.enterContext(patch("builtins.print"))

    def test_no_charge_without_confirm(self):
        with patch.object(pigs, "connect") as connect, patch("builtins.input", return_value="n"):
            pigs.run(pigs.race.JIELIDOU, dry=True)
            pigs.run(pigs.race.VOICE)
            connect.assert_not_called()

    def test_both_tracks_and_cache(self):
        for voice, slot in [(pigs.race.JIELIDOU, "book-alternate"), (pigs.race.VOICE, "book-default")]:
            with patch.object(pigs, "connect", return_value=fake), patch("builtins.input", return_value="y"):
                full = pigs.run(voice)
            self.assertEqual(full.read_bytes()[4:8], b"ftyp")
            folder = pigs.race.DEST.parent.parent / pigs.race.PIGS_REVISION / slot
            manifest = json.loads((folder / "manifest.json").read_text())
            self.assertEqual((manifest["locale"], manifest["voice"], manifest["speed"]), ("en-US", voice, 0.9))
            self.assertTrue(pigs.race.installed(folder, voice, pigs.race.PIGS_REVISION, pigs.DIGEST, 6))
            with patch.object(pigs, "connect", side_effect=AssertionError):
                self.assertEqual(pigs.run(voice), full)
                full.unlink()
                self.assertTrue(pigs.run(voice).exists())

    def test_english_voice_request(self):
        with patch.dict("os.environ", DASHSCOPE_API_KEY="fixture"), patch.object(pigs.race, "live_fetch") as live, patch.dict("sys.modules", websocket=object()):
            pigs.connect(pigs.race.JIELIDOU)
            live.assert_called_once_with("fixture", "longjielidou_v3", "en", 0.9)

    def test_single_file_without_project(self):
        import runpy
        script = pigs.race.ROOT / "scripts/three-pigs.py"
        run = runpy.run_path(str(script))["run"]
        ns = run.__globals__
        self.assertEqual(ns["LINES"], [p["sentences"][0] for p in pigs.story()["pages"]])
        ns.update(ROOT=pigs.ROOT, OUTPUT=pigs.ROOT / "export", connect=lambda _: fake)
        with patch("builtins.input", return_value="y"):
            output = run(pigs.race.JIELIDOU)
        self.assertEqual(output.read_bytes()[4:8], b"ftyp")
        self.assertEqual(len(list(output.parent.rglob("*.m4a"))), 7)
        ns["connect"] = lambda _: self.fail("重复请求")
        self.assertEqual(run(pigs.race.JIELIDOU), output)

    def test_independent_mac_launchers(self):
        import os
        import subprocess
        scripts = pigs.race.ROOT / "scripts"
        for suffix, voice in [("jielidou", pigs.race.JIELIDOU), ("huhu", pigs.race.VOICE)]:
            launcher = scripts / f"three-pigs-{suffix}.command"
            self.assertIn((scripts / "three-pigs.py").read_text(), launcher.read_text())
            self.assertNotIn("$(cat <<", launcher.read_text())
            subprocess.run(["bash", "-n", str(launcher)], check=True)
            with TemporaryDirectory() as home:
                for flags in [["--dry-run"], []]:
                    result = subprocess.run(["bash", str(launcher), *flags], cwd=home,
                                            env={"HOME": home, "PATH": os.environ["PATH"]},
                                            input="n\n", text=True, capture_output=True, check=True)
                    self.assertIn(voice, result.stdout)
                    self.assertIn("需要新合成 6 页", result.stdout)
                    self.assertEqual("输入 y" in result.stdout, not flags)
                    self.assertFalse(list(Path(home).iterdir()))
