import base64
import io
import json
import unittest
import wave
from unittest.mock import patch

from .provider import ProviderError, fixture_recording
from .provider_cosy import (
    CosyVoiceProvider,
    ENROLLMENT_PATH,
    HOST,
    SYNTHESIS_URL,
    _DashScopeTransport,
    _prefix,
)


VOICE_ID = "local-voice"
CONSENT_ID = "local-consent"
KEY = "fake-test-key"
MODEL = "cosyvoice-v3-flash"
PROFILE = f"{MODEL}-{_prefix(VOICE_ID, CONSENT_ID)}-vendor123"


def narration(frame=b"\x00\x08" * 40 + b"\x00\xf8" * 40):
    output = io.BytesIO()
    with wave.open(output, "wb") as writer:
        writer.setparams((1, 2, 24_000, 0, "NONE", "not compressed"))
        writer.writeframes(frame * (4800 // len(frame)))
    return output.getvalue()


class Vendor:
    def __init__(self):
        self.voices = {}
        self.requests = []
        self.deleted = []
        self.delay_deletion = False
        self.lost_create_response = False
        self.synthesizes = []
        self.audio = narration()

    def enrollment(self, action, **parameters):
        self.requests.append((action, parameters))
        if action == "list_voice":
            return {"voice_list": [{"voice_id": profile} for profile in self.voices]}
        if action == "create_voice":
            self.voices[PROFILE] = "OK"
            if self.lost_create_response:
                raise ProviderError("cosyvoice_unavailable", retryable=True)
            return {"voice_id": PROFILE}
        profile = parameters["voice_id"]
        if action == "query_voice":
            return {"status": self.voices[profile]} if profile in self.voices else None
        if action == "delete_voice":
            self.deleted.append(profile)
            if not self.delay_deletion:
                self.voices.pop(profile, None)
            return {}

    def synthesis(self, *args):
        self.synthesizes.append(args)
        return self.audio


class CosyVoiceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sample = fixture_recording()
        cls.statement = fixture_recording(4)

    def setUp(self):
        self.vendor = Vendor()
        self.provider = CosyVoiceProvider(KEY, transport=self.vendor)

    def clone(self, **kwargs):
        return self.provider.clone(VOICE_ID, CONSENT_ID, self.sample, self.statement, **kwargs)

    def test_enrollment_checks_attestation_and_recording_before_any_vendor_operation(self):
        with self.assertRaisesRegex(ProviderError, "consent_unverified"):
            self.clone()
        with self.assertRaisesRegex(ProviderError, "invalid_wav"):
            self.provider.clone(VOICE_ID, CONSENT_ID, self.sample, b"bad", verified=True)
        self.assertEqual(self.vendor.requests, [])

    def test_enrollment_sends_only_sample_and_is_idempotent(self):
        self.assertEqual(self.clone(verified=True), PROFILE)
        self.assertEqual(self.clone(verified=True), PROFILE)
        requests = [params for action, params in self.vendor.requests if action == "create_voice"]
        self.assertEqual(len(requests), 1)
        request = requests[0]
        self.assertEqual(request["target_model"], MODEL)
        self.assertEqual(request["language_hints"], ["en"])
        self.assertEqual(set(request), {"target_model", "prefix", "url", "language_hints"})
        self.assertEqual(request["prefix"], _prefix(VOICE_ID, CONSENT_ID))
        scheme, encoded = request["url"].split(",", maxsplit=1)
        self.assertEqual(scheme, "data:audio/wav;base64")
        self.assertEqual(base64.b64decode(encoded), self.sample)

    def test_ambiguous_create_is_reconciled_without_another_mutating_request(self):
        with self.assertRaisesRegex(ProviderError, "cosyvoice_enrollment_pending") as context:
            self.clone(verified=True, allow_create=False)
        self.assertTrue(context.exception.retryable)
        self.vendor.lost_create_response = True
        with self.assertRaisesRegex(ProviderError, "cosyvoice_unavailable"):
            self.clone(verified=True)
        self.assertEqual(self.clone(verified=True, allow_create=False), PROFILE)
        self.assertEqual(sum(action == "create_voice" for action, _ in self.vendor.requests), 1)

    def test_revoke_queries_and_deletes_vendor_model_without_known_profile(self):
        self.clone(verified=True)
        self.vendor.delay_deletion = True
        with self.assertRaisesRegex(ProviderError, "cosyvoice_delete_pending") as context:
            self.provider.delete(VOICE_ID, CONSENT_ID)
        self.assertTrue(context.exception.retryable)
        self.vendor.delay_deletion = False
        other = f"{MODEL}-{_prefix('another', 'consent')}-vendor123"
        self.vendor.voices[other] = "OK"
        self.provider.delete(VOICE_ID, CONSENT_ID, PROFILE)
        self.assertEqual(self.vendor.deleted, [PROFILE, PROFILE])
        self.assertEqual(self.vendor.voices, {other: "OK"})
        with self.assertRaisesRegex(ProviderError, "cosyvoice_invalid_profile"):
            self.provider.delete(VOICE_ID, CONSENT_ID, other)
        self.assertEqual(self.vendor.deleted, [PROFILE, PROFILE])

    def test_synthesis_waits_for_model_and_rejects_nonmatching_wav(self):
        self.vendor.voices[PROFILE] = "DEPLOYING"
        with self.assertRaisesRegex(ProviderError, "cosyvoice_voice_not_ready") as context:
            self.provider.synthesize(PROFILE, "Hello", "en-US")
        self.assertTrue(context.exception.retryable)
        self.assertFalse(self.vendor.synthesizes)
        self.vendor.voices[PROFILE] = "OK"
        self.assertEqual(self.provider.synthesize(PROFILE, "Hello", "en-US", 0.95), narration())
        self.assertEqual(self.vendor.synthesizes, [(MODEL, PROFILE, "Hello", "en", 0.95)])
        self.vendor.audio = fixture_recording(1)
        with self.assertRaisesRegex(ProviderError, "cosyvoice_invalid_audio"):
            self.provider.synthesize(PROFILE, "Hello", "en-US")

    def test_silent_clipped_and_noisy_output_is_rejected(self):
        self.vendor.voices[PROFILE] = "OK"
        for frame in (b"\0\0", b"\xff\x7f", b"\0\x08\0\xf8"):
            self.vendor.audio = narration(frame)
            with self.assertRaisesRegex(ProviderError, "cosyvoice_invalid_audio"):
                self.provider.synthesize(PROFILE, "Hello", "en-US")

    def test_explicit_provider_configuration_fail_closed(self):
        with patch.dict("os.environ", {}, clear=True):
            with self.assertRaisesRegex(ProviderError, "cosyvoice_credentials"):
                CosyVoiceProvider.from_environment()
        with patch.dict("os.environ", {
            "DASHSCOPE_API_KEY": KEY,
            "LEVELTALES_COSYVOICE_MODEL": "other-vendor",
        }):
            with self.assertRaisesRegex(ProviderError, "cosyvoice_model"):
                CosyVoiceProvider.from_environment()


class MockHTTP:
    def __init__(self):
        self.status = 200
        self.data = {}
        self.requests = []
        self.closed = False

    def request(self, method, path, body, headers):
        self.requests.append((method, path, json.loads(body), headers))

    def getresponse(self):
        return self

    def read(self, _size):
        return json.dumps(self.data).encode()

    def close(self):
        self.closed = True


class MockWS:
    def __init__(self, failure=False):
        self.frames = []
        self.messages = iter(("task-started", "task-failed") if failure else (
            "task-started", narration()[:200], "result-generated", narration()[200:], "task-finished",
        ))
        self.closed = False

    def send(self, message):
        self.frames.append(json.loads(message))

    def settimeout(self, interval):
        self.timeout = interval

    def recv(self):
        frame = next(self.messages)
        if isinstance(frame, bytes):
            return frame
        header = {"event": frame, "task_id": self.frames[0]["header"]["task_id"]}
        if frame == "task-failed":
            header["error_message"] = "sensitive text from provider"
        return json.dumps({"header": header})

    def close(self):
        self.closed = True


class WireContractTests(unittest.TestCase):
    def test_enrollment_actions_use_fixed_tls_host_bearer_and_provider_fields(self):
        connection = MockHTTP()

        def connect(host, timeout):
            self.assertEqual((host, timeout), (HOST, 15))
            return connection

        transport = _DashScopeTransport(KEY, connect_http=connect)
        connection.data = {"output": {"voice_list": []}, "request_id": "public-identifier"}
        self.assertEqual(transport.enrollment("list_voice", prefix="abcdef012"), {"voice_list": []})
        method, path, body, headers = connection.requests[0]
        self.assertEqual((method, path), ("POST", ENROLLMENT_PATH))
        self.assertEqual(headers, {"Authorization": f"Bearer {KEY}", "Content-Type": "application/json"})
        self.assertEqual(body, {"model": "voice-enrollment", "input": {
            "action": "list_voice", "prefix": "abcdef012",
        }})
        self.assertTrue(connection.closed)
        connection.status = 404
        connection.data = {"code": "VoiceNotFound", "message": "private upstream details"}
        self.assertIsNone(transport.enrollment("query_voice", voice_id=PROFILE))
        connection.status = 503
        connection.data = {"code": "ServerError", "message": KEY}
        with self.assertRaisesRegex(ProviderError, "^cosyvoice_unavailable$") as context:
            transport.enrollment("query_voice", voice_id=PROFILE)
        self.assertTrue(context.exception.retryable)

    def test_websocket_runs_continues_and_finishes_before_returning_audio(self):
        socket = MockWS()

        def connect(url, *, header, timeout, redirect_limit, http_no_proxy):
            self.assertEqual((url, header, timeout), (SYNTHESIS_URL, {"Authorization": f"Bearer {KEY}"}, 15))
            self.assertEqual((redirect_limit, http_no_proxy), (0, [HOST]))
            return socket

        transport = _DashScopeTransport(KEY, connect_ws=connect)
        self.assertEqual(transport.synthesis(MODEL, PROFILE, "Hello", "en", 0.9), narration())
        self.assertEqual([frame["header"]["action"] for frame in socket.frames], [
            "run-task", "continue-task", "finish-task",
        ])
        self.assertEqual(len({frame["header"]["task_id"] for frame in socket.frames}), 1)
        self.assertEqual(socket.frames[0]["payload"]["parameters"], {
            "voice": PROFILE, "format": "wav", "sample_rate": 24_000,
            "text_type": "PlainText", "rate": 0.9, "language_hints": ["en"],
            "volume": 50, "pitch": 1.0,
        })
        self.assertEqual(socket.frames[1]["payload"]["input"], {"text": "Hello"})
        self.assertTrue(socket.closed)

    def test_websocket_api_failure_drops_vendor_error_body(self):
        socket = MockWS(failure=True)
        transport = _DashScopeTransport(KEY, connect_ws=lambda *_args, **_kwargs: socket)
        with self.assertRaisesRegex(ProviderError, "^cosyvoice_synthesis_failed$"):
            transport.synthesis(MODEL, PROFILE, "Hello", "en", 1)
        self.assertTrue(socket.closed)


if __name__ == "__main__":
    unittest.main()
