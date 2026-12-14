import hashlib
import io
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import patch
import wave

from server import app, core, read_along_narration as narration


class DeviceNarrationTests(TestCase):
    def test_bedtime_duration_uses_real_track_seconds_including_pauses(self):
        for seconds in (25, 50):
            narration.validate_bedtime_duration([{"seconds": seconds}] * 12)
        for seconds in (24.99, 50.01):
            with self.assertRaises(ValueError):
                narration.validate_bedtime_duration([{"seconds": seconds}] * 12)

    def test_only_reviewed_audio_for_the_exact_release_is_served(self):
        source = next(iter(narration.books().values()))
        revision = source["versionID"]
        with TemporaryDirectory() as directory, patch.dict("os.environ", {"LEVELTALES_DEVICE_NARRATION_DIR": directory}):
            folder = Path(directory) / revision
            folder.mkdir()
            wav = io.BytesIO()
            with wave.open(wav, "wb") as output:
                output.setparams((1, 2, 24_000, 0, "NONE", "not compressed"))
                output.writeframes(b"\0\0" * 24_000)
            audio = wav.getvalue()
            (folder / "1.wav").write_bytes(audio)
            manifest = {"versionId": revision, "provider": "cosyvoice", "model": narration.DEFAULT_MODEL,
                        "voice": narration.DEFAULT_VOICE, "locale": source["language"], "pages": [
                {"number": index, "starts": [offset / len(page["sentences"]) for offset in range(len(page["sentences"]))],
                 "seconds": 1, "sha256": hashlib.sha256(audio).hexdigest()}
                for index, page in enumerate(source["pages"], 1)]}
            (folder / "manifest.json").write_text(json.dumps(manifest))
            url = f"/v1/read-along/device-narration/{revision}"
            with core.connect(":memory:") as db:
                core.install(db)
                with db:
                    parent = core.provision(db, role="parent", adult=True)
                def read(path):
                    return app.dispatch(db, "GET", url + path, {}, bearer=parent["token"])
                with self.assertRaises(core.APIError):
                    read("/manifest")
                fingerprint = hashlib.sha256(json.dumps(manifest, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
                review = {"manifestSha256": fingerprint, "femaleVoice": True, "pace": True}
                (folder / "review.json").write_text(json.dumps(review))
                with self.assertRaises(core.APIError):
                    read("/manifest")
                review["phrasing"] = True
                (folder / "review.json").write_text(json.dumps(review))
                self.assertEqual(read("/manifest")[1]["releaseId"], fingerprint)
                with self.assertRaises(core.APIError):
                    app.dispatch(db, "GET", url + "/manifest", {})
                with self.assertRaises(core.APIError):
                    read("/1?release=other")
                self.assertEqual(read("/1?release=" + fingerprint), (200, audio))
                (folder / "1.wav").write_bytes(b"wrong")
                with self.assertRaises(core.APIError):
                    read("/1?release=" + fingerprint)
