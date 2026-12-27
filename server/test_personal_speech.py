import base64
import os
from unittest import TestCase
from unittest.mock import patch
from pathlib import Path
import subprocess

from . import personal_speech as ps, app, core


class PersonalSpeechTests(TestCase):
    body = dict(text="晚安，小伙伴。", consent=True, version=ps.VERSION)

    def test_no_extra_data(self):
        for edits in [dict(consent=False),dict(consent=1),dict(text=""),dict(text="a"*301),
                      dict(profile="child"),dict(version="unknown")]:
            with self.assertRaises(ValueError):
                ps.render({**self.body,**edits})

    def test_disabled_by_default(self):
        with patch.dict(os.environ, {"LEVELTALES_DEV_YUNXIA":"0"}):
            with self.assertRaises(core.APIError):
                app.dispatch(None, "POST", "/v1/personal-speech", self.body)

    def test_convert_fixture(self):
        try:
            import imageio_ffmpeg
        except ImportError:
            self.skipTest("optional developer speech dependency")
        ff = imageio_ffmpeg.get_ffmpeg_exe()
        path = Path(__file__).resolve().parents[1]/"LevelTales/ReadAlongMedia/Family/Trip/audio/01.m4a"
        mp3 = subprocess.check_output([ff,"-v","error","-i",str(path),"-f","mp3","pipe:1"])
        with patch.object(ps,"edge",return_value=mp3) as provider:
            reply = ps.render(self.body)
            provider.assert_awaited_once_with(self.body["text"])
        audio = base64.b64decode(reply["audio"])
        self.assertEqual(audio[4:8],b"ftyp")
        subprocess.run([ff,"-v","error","-xerror","-i","pipe:0","-f","null","-"],input=audio,check=True)
