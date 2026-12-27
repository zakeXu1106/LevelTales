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
        with patch.dict(os.environ, {"LEVELTALES_DEV_BAILIAN":"0"}):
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
        with patch.object(ps,"bailian",return_value=mp3) as provider:
            reply = ps.render(self.body)
            provider.assert_called_once_with(self.body["text"], "longhuhu_v3")
        audio = base64.b64decode(reply["audio"])
        self.assertEqual(audio[4:8],b"ftyp")
        subprocess.run([ff,"-v","error","-xerror","-i","pipe:0","-f","null","-"],input=audio,check=True)

    def test_bailian_stream(self):
        import json
        from unittest.mock import MagicMock
        try:
            import websocket
            import certifi
        except ImportError:
            self.skipTest("optional Bailian dependencies")
        for voice in ps.VOICES.values():
            sock = MagicMock()
            def event(name):
                return json.dumps({"header":{"event":name, "task_id":"task"}})
            sock.recv.side_effect = [event("task-started"), b"sound",event("task-finished")]
            with patch.object(websocket, "create_connection",return_value=sock), patch.object(ps,"key","fixture"), patch.object(ps.uuid,"uuid4") as task:
                task.return_value.hex="task"
                self.assertEqual(ps.bailian("晚安",voice),b"sound")
            frames=[json.loads(c.args[0]) for c in sock.send.call_args_list]
            self.assertEqual(frames[0]["payload"]["parameters"]["voice"],voice)
            self.assertEqual(frames[1]["payload"]["input"],dict(text="晚安"))
            sock.close.assert_called_once()
