import io
import json
import os
import uuid
import unittest
import wave
from unittest.mock import Mock, patch
from xml.etree import ElementTree as ET

from server.provider import (
    AzureConfig, AzureSpeechProvider, FakeProvider, ProviderError,
    fixture_recording, get_provider, quality_check,
)


class VoiceProviderTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sample = fixture_recording(10)
        cls.statement = fixture_recording(2)
        cls.voice_id, cls.consent_id = str(uuid.uuid4()), str(uuid.uuid4())

    def setUp(self):
        self.transport = Mock()
        self.reserve = Mock(return_value=True)
        self.attest = Mock(return_value=True)
        self.azure = AzureSpeechProvider(AzureConfig("region1", "test-project", "test-value", True),
                                         reserve=self.reserve, attest=self.attest, transport=self.transport)

    def resource(self, kind, status="Succeeded"):
        content = {"projectId": "test-project", "status": status,
                   "id": self.consent_id if kind == "consent" else self.voice_id}
        if kind == "voice":
            content.update(consentId=self.consent_id, speakerProfileId="test-profile")
        return 200, json.dumps(content).encode()

    def clone(self, verified=True):
        return self.azure.clone(self.voice_id, self.consent_id, self.sample, self.statement,
                                locale="en-US", subject_name="Test", organization="Example", verified=verified)

    def assert_code(self, code, fn):
        with self.assertRaises(ProviderError) as failure:
            fn()
        self.assertEqual(code, failure.exception.code)
        return failure.exception

    def test_no_provider_credentials_or_token_enable_cloud(self):
        with patch.dict(os.environ, {"SPEECH_KEY": "only-an-example"}, clear=True):
            self.assertIsInstance(get_provider(), FakeProvider)
        with patch.dict(os.environ, {"LEVELTALES_VOICE_PROVIDER": "azure"}):
            self.assert_code("provider_disabled", get_provider)
        self.assert_code("provider_disabled", lambda: AzureSpeechProvider(
            AzureConfig("region1", "test-project", "test-value"), reserve=self.reserve, attest=self.attest))
        self.transport.assert_not_called()

    def test_offline_profile_never_learns_source_voice(self):
        local = FakeProvider()
        profile = local.clone(self.voice_id, self.consent_id, self.sample, self.statement)
        self.assertEqual(profile, local.clone(self.voice_id, self.consent_id, b"", b""))
        audio = local.synthesize(profile, "Hello!", "en-US")
        self.assertEqual(audio, local.synthesize(profile, "Hello!", "en-US"))
        self.assertNotEqual(audio, self.sample)
        self.assertGreater(quality_check(audio, min_seconds=0.2), 0.5)

    def test_audio_qc_rejects_bad_format_short_silent_clipped_noisy_and_truncated(self):
        def altered(pcm):
            output = io.BytesIO()
            with wave.open(output, "wb") as writer:
                writer.setparams((1, 2, 16_000, 0, "NONE", "not compressed"))
                writer.writeframes(pcm)
            return output.getvalue()

        for code, data in (
            ("sample_duration", self.statement),
            ("invalid_wav", b"not-wav"),
            ("invalid_wav", self.sample[:-10]),
            ("sample_silent", altered(b"\x00\x00" * 160_000)),
            ("sample_clipped", altered(b"\xff\x7f" * 160_000)),
            ("sample_noise", altered(b"\xe8\x03\x18\xfc" * 80_000)),
        ):
            with self.subTest(code=code):
                self.assert_code(code, lambda: quality_check(data))
        self.assertEqual(10, quality_check(self.sample))

    def test_verified_subject_and_exact_sample_attestation_required(self):
        self.assert_code("verification_required", lambda: self.clone(False))
        self.attest.return_value = False
        self.assert_code("verification_required", self.clone)
        self.reserve.assert_not_called()
        self.transport.assert_not_called()
        self.assertEqual(self.consent_id, self.attest.call_args.args[0].consent_id)

    def test_pending_then_reconciled_without_second_consent_post(self):
        self.transport.side_effect = [
            (404, b""), self.resource("consent", "Running"),
            self.resource("consent"), (404, b""), self.resource("voice"),
        ]
        self.assertTrue(self.assert_code("provider_pending", self.clone).retryable)
        self.assertEqual("test-profile", self.clone())
        self.assertEqual(["GET", "POST", "GET", "GET", "POST"],
                         [call.args[0] for call in self.transport.call_args_list])
        self.assertEqual([("consents", 1), ("personalvoices", 1)],
                         [call.args for call in self.reserve.call_args_list])
        _, url, headers, payload = self.transport.call_args_list[1].args
        self.assertIn(f"/consents/{self.consent_id}?", url)
        self.assertIn("multipart/form-data", headers["Content-Type"])
        self.assertIn(b'name="voiceTalentName"', payload)
        self.assertIn(self.statement, payload)
        self.assertNotIn(self.sample, payload)

    def test_approved_budget_required_before_synthesis_or_enrollment_post(self):
        self.reserve.return_value = False
        self.assert_code("budget_exhausted", lambda: self.azure.synthesize("profile", "Hi!", "en-US"))
        self.transport.assert_not_called()
        self.transport.return_value = 404, b""
        self.assert_code("budget_exhausted", self.clone)
        self.assertEqual(["GET"], [call.args[0] for call in self.transport.call_args_list])

    def test_plain_text_rendered_as_text_and_cost_reserved(self):
        self.transport.return_value = 200, self.statement
        sample_text = "Tom & Pip see <fish>."
        self.assertEqual(self.statement, self.azure.synthesize('x"&', sample_text, "en-US", speed=0.9))
        _, url, headers, payload = self.transport.call_args.args
        self.assertTrue(url.endswith(".tts.speech.microsoft.com/cognitiveservices/v1"))
        self.assertIn("mono-pcm", headers["X-Microsoft-OutputFormat"])
        ssml = ET.fromstring(payload)
        self.assertEqual(sample_text, "".join(ssml.itertext()))
        self.assertEqual('x"&', ssml.find(".//{http://www.w3.org/2001/mstts}ttsembedding").get("speakerProfileId"))
        self.reserve.assert_called_once_with("tts_characters", len(sample_text))

    def test_lost_or_invalid_tts_result_is_never_automatically_retried(self):
        for result in (TimeoutError(), (502, b"internal details"), (200, b"broken audio")):
            self.transport.side_effect = [result]
            failure = self.assert_code("outcome_unknown", lambda: self.azure.synthesize("profile", "Hi", "en-US"))
            self.assertFalse(failure.retryable)

    def test_delete_reconciles_provider_before_local_success(self):
        self.transport.side_effect = [
            self.resource("voice"), (202, b""), self.resource("voice"),
            (404, b""), self.resource("consent"), (204, b""), (404, b""),
        ]
        delete = lambda: self.azure.delete(self.voice_id, self.consent_id)
        self.assertTrue(self.assert_code("provider_pending", delete).retryable)
        delete()
        self.assertEqual(["GET", "DELETE", "GET", "GET", "GET", "DELETE", "GET"],
                         [call.args[0] for call in self.transport.call_args_list])
        self.reserve.assert_not_called()


if __name__ == "__main__":
    unittest.main()
