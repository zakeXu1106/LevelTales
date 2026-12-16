import hashlib
import io
import json
import math
from pathlib import Path
import struct
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import patch
import wave

from server import core, read_along_narration as narration, voice_roles


class StubSpeech:
    def __init__(self):
        self.calls = []

    def synthesis(self, model, speaker, text, language, rate):
        self.calls.append((model, speaker, text, language, rate))
        stream = io.BytesIO()
        with wave.open(stream, "wb") as wav:
            wav.setparams((1, 2, 24000, 0, "NONE", "not compressed"))
            wav.writeframes(struct.pack("<4800h", *(int(4000*math.sin(i*.09)) for i in range(4800))))
        return stream.getvalue()


class VoiceRolesTests(TestCase):
    def test_no_family_or_child_or_unknown_accent_as_system_book(self):
        registry = voice_roles.registry()
        for key, language in [("family_clone", "zh"), ("child_character", "zh"), ("english_native-gb", "en"),
                              ("english_native-us", "zh_en_mixed"), ("dad", "zh_en_mixed")]:
            with self.assertRaises(ValueError):
                voice_roles.variant(registry, key, language)
        self.assertEqual(voice_roles.variant(registry, "bedtime-fallback", "zh_en_mixed")["voice_id"],
                         registry["voice_roles"]["bedtime"]["fallback_voice_id"])

    def test_every_book_has_full_metadata_and_unmarked_lines_are_narration(self):
        for book in core.read_along_books():
            meta = voice_roles.metadata(book)
            self.assertIn(meta["scene"], voice_roles.SCENES)
            self.assertEqual(meta["language"], book["language"][:2])
            self.assertEqual([item["text"] for item in meta["segments"]],
                             [text for page in book["pages"] for text in page["sentences"]])
            self.assertTrue(all(s["type"] == "narration" for s in meta["segments"]))

    def test_cache_key_binds_every_render_parameter(self):
        config = voice_roles.registry()
        cast = voice_roles.variant(config, "bedtime", "zh")
        def key(voice=cast, emotion="habit"):
            return voice_roles.cache_key("book", "p1", "text", voice, emotion, "zh-CN")
        for field in ("rate", "model", "provider", "voice_id", "voice_role", "version"):
            self.assertNotEqual(key(), key({**cast, field: "different"}))
        self.assertNotEqual(key(), key(emotion="family"))

    def test_whole_page_reuse_review_and_registry_rollover(self):
        mock = StubSpeech()
        revision, book = next(iter(narration.books().items()))
        actor = {"family": "test"}
        path = f"/read-along/device-narration/{revision}/bedtime"
        config = voice_roles.registry()
        with TemporaryDirectory() as temp, patch.dict("os.environ", {"LEVELTALES_DEVICE_NARRATION_DIR": temp}), \
                patch.object(voice_roles, "registry", return_value=config):
            for _ in range(2):
                narration.build_role(Path(temp), mock, revision, "bedtime")
            self.assertEqual(len(mock.calls), len(book["pages"]))
            self.assertEqual(mock.calls[0][2], "".join(book["pages"][0]["sentences"]))
            self.assertEqual(mock.calls[0][4], config["voice_roles"]["bedtime"]["rate"])
            folder = Path(temp) / revision / "bedtime"
            raw = json.loads((folder / "manifest.json").read_text())
            digest = hashlib.sha256(json.dumps(raw, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
            (folder / "review.json").write_text(json.dumps({"manifestSha256": digest, "roleApproved": True,
                                                            "pace": True, "expression": True}))
            def read():
                return narration.handle(actor, "GET", path + "/manifest", {})[1]
            config["reviewed"] = False
            with self.assertRaises(core.APIError):
                read()
            config["reviewed"] = True
            self.assertEqual(read()["pages"][0]["starts"], [])
            self.assertTrue(read()["pageOnly"])
            self.assertTrue(narration.handle(actor, "GET", path + "/1", {"release": digest})[1].startswith(b"RIFF"))
            with patch.object(narration, "encode_aac", return_value=b"stubftyp-aac") as encoder:
                narration.package_role(Path(temp), Path(temp)/"approved", revision, "bedtime")
                self.assertEqual(encoder.call_count, len(book["pages"]))
                package = json.loads((Path(temp)/"approved"/revision/"bedtime"/"manifest.json").read_text())
                self.assertEqual(package["pages"][0]["format"], "aac")
            config["version"] += "-new"
            with self.assertRaises(core.APIError):
                read()
