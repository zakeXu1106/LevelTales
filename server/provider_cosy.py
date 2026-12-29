"""Alibaba Cloud Model Studio CosyVoice wire adapter.

Enrollment: https://help.aliyun.com/zh/model-studio/cosyvoice-voice-cloning
Synthesis: https://help.aliyun.com/zh/model-studio/cosyvoice-websocket-api
The actions and frame schema also follow DashScope SDK 1.27.8, audio/tts_v2.
"""
from __future__ import annotations

import base64
import hashlib
import http.client
import json
import os
import re
import time
import uuid
from collections.abc import Callable

from .provider import ProviderError, _check_signal, _check_synthesis, _pcm, quality_check


HOST = "dashscope.aliyuncs.com"
ENROLLMENT_PATH = "/api/v1/services/audio/tts/customization"
SYNTHESIS_URL = f"wss://{HOST}/api-ws/v1/inference"
MODELS = {"cosyvoice-v2", "cosyvoice-v3-flash", "cosyvoice-v3-plus"}
MISSING_VOICE = {"VoiceNotFound", "VoiceIdNotFound", "Voice.NotFound"}
PAGE_SIZE = 10
MAX_AUDIO_SECONDS = 120
MAX_WAV_BYTES = 24_000 * 2 * MAX_AUDIO_SECONDS + 65_536


def _language(locale: str) -> str:
    if locale not in {"en-US", "zh-CN"}:
        raise ProviderError("invalid_synthesis")
    return {"en-US": "en", "zh-CN": "zh"}[locale]


def _prefix(voice_id: str, consent_id: str) -> str:
    # Keep the full permitted entropy in a provider prefix of fewer than 10 chars.
    digest = hashlib.sha256(f"leveltales\0{voice_id}\0{consent_id}".encode()).digest()
    number = int.from_bytes(digest, "big") % 36**9
    digits = "0123456789abcdefghijklmnopqrstuvwxyz"
    result = []
    for _ in range(9):
        number, remainder = divmod(number, 36)
        result.append(digits[remainder])
    return "".join(reversed(result))


def _belongs(profile: str, prefix: str) -> bool:
    return isinstance(profile, str) and any(
        re.fullmatch(re.escape(f"{model}-{prefix}-") + r"[A-Za-z0-9_-]{6,128}", profile)
        is not None
        for model in MODELS
    )


def _model_of(profile: str) -> str:
    for model in MODELS:
        if re.fullmatch(re.escape(model) + r"-[0-9a-z]{9}-[A-Za-z0-9_-]{6,128}", profile):
            return model
    raise ProviderError("invalid_synthesis")


class _DashScopeTransport:
    def __init__(self, key: str, connect_http=http.client.HTTPSConnection, connect_ws=None):
        self._key = key
        self._connect_http = connect_http
        self._connect_ws = connect_ws

    def enrollment(self, action: str, **parameters) -> dict | None:
        body = json.dumps({"model": "voice-enrollment", "input": {"action": action, **parameters}})
        connection = self._connect_http(HOST, timeout=15)
        try:
            connection.request("POST", ENROLLMENT_PATH, body, {
                "Authorization": f"Bearer {self._key}",
                "Content-Type": "application/json",
            })
            response = connection.getresponse()
            raw = response.read(1_048_577)
        except (OSError, http.client.HTTPException):
            raise ProviderError("cosyvoice_unavailable", retryable=True) from None
        finally:
            connection.close()
        try:
            if len(raw) > 1_048_576:
                raise ValueError
            payload = json.loads(raw)
            if not isinstance(payload, dict):
                raise ValueError
        except (ValueError, UnicodeError):
            raise ProviderError("cosyvoice_invalid_response", retryable=True) from None
        if response.status != 200 or payload.get("code"):
            code = payload.get("code")
            if response.status in (401, 403):
                raise ProviderError("cosyvoice_credentials")
            if response.status in (408, 429) or response.status >= 500:
                raise ProviderError("cosyvoice_unavailable", retryable=True)
            if (action in {"delete_voice", "query_voice"} and response.status in (200, 400, 404)
                    and isinstance(code, str) and code in MISSING_VOICE):
                return None
            raise ProviderError("cosyvoice_enrollment_rejected")
        if action == "delete_voice":
            return {}
        output = payload.get("output")
        if not isinstance(output, dict):
            raise ProviderError("cosyvoice_invalid_response", retryable=True)
        return output

    def synthesis(self, model: str, profile: str, text: str, language: str, speed: float, *,
                  raw_pcm: bool = False) -> bytes:
        # Load only for configured server-side synthesis. Fixture mode has no dependency.
        transport_errors: tuple[type[Exception], ...] = (OSError, TimeoutError)
        connect = self._connect_ws
        if connect is None:
            try:
                from websocket import WebSocketException, create_connection
            except ImportError:
                raise ProviderError("cosyvoice_dependency") from None
            transport_errors += (WebSocketException,)
            connect = create_connection

        socket = None
        deadline = time.monotonic() + 60
        task = uuid.uuid4().hex
        common = {"model": model, "task_group": "audio", "task": "tts", "function": "SpeechSynthesizer"}

        def send(action: str, payload: dict):
            socket.send(json.dumps({
                "header": {"action": action, "task_id": task, "streaming": "duplex"},
                "payload": payload,
            }))

        def remaining():
            interval = deadline - time.monotonic()
            if interval <= 0:
                raise ProviderError("cosyvoice_unavailable", retryable=True)
            socket.settimeout(min(15, interval))

        try:
            socket = connect(
                SYNTHESIS_URL, header={"Authorization": f"Bearer {self._key}"}, timeout=15,
                redirect_limit=0, http_no_proxy=[HOST],
            )
            send("run-task", {**common, "input": {}, "parameters": {
                "voice": profile, "format": "pcm" if raw_pcm else "wav", "sample_rate": 24_000,
                "text_type": "PlainText", "rate": speed, "language_hints": [language],
                "volume": 50, "pitch": 1.0,
            }})
            audio = bytearray()
            started = False
            while True:
                remaining()
                message = socket.recv()
                if isinstance(message, bytes):
                    if not started or len(audio) + len(message) > MAX_WAV_BYTES:
                        raise ProviderError("cosyvoice_invalid_audio", retryable=True)
                    audio.extend(message)
                    continue
                if not message:
                    raise ProviderError("cosyvoice_unavailable", retryable=True)
                header = json.loads(message)["header"]
                if not isinstance(header, dict) or header["task_id"] != task:
                    raise ValueError
                event = header.get("event")
                if event == "task-failed":
                    raise ProviderError("cosyvoice_synthesis_failed", retryable=True)
                if event == "task-started" and not started:
                    started = True
                    send("continue-task", {**common, "input": {"text": text}})
                    send("finish-task", {"input": {}})
                elif event == "task-finished" and started:
                    return bytes(audio)
                elif event != "result-generated":
                    raise ValueError
        except transport_errors:
            raise ProviderError("cosyvoice_unavailable", retryable=True) from None
        except (KeyError, TypeError, ValueError):
            raise ProviderError("cosyvoice_invalid_response", retryable=True) from None
        finally:
            if socket is not None:
                socket.close()


class CosyVoiceProvider:
    name = "cosyvoice"

    def __init__(self, key: str, *, model: str = "cosyvoice-v3-flash", transport=None):
        if not key or any(character.isspace() for character in key):
            raise ProviderError("cosyvoice_credentials")
        if model not in MODELS:
            raise ProviderError("cosyvoice_model")
        self._model = model
        self._transport = transport if transport is not None else _DashScopeTransport(key)

    @classmethod
    def from_environment(cls):
        return cls(
            os.environ.get("DASHSCOPE_API_KEY", "").strip(),
            model=os.environ.get("LEVELTALES_COSYVOICE_MODEL", "").strip(),
        )

    def _profiles(self, prefix: str) -> set[str]:
        profiles = set()
        for index in range(10):
            output = self._transport.enrollment(
                "list_voice", prefix=prefix, page_index=index, page_size=PAGE_SIZE,
            )
            voices = (output or {}).get("voice_list")
            if not isinstance(voices, list) or len(voices) > PAGE_SIZE:
                raise ProviderError("cosyvoice_invalid_response", retryable=True)
            for item in voices:
                if not isinstance(item, dict):
                    raise ProviderError("cosyvoice_invalid_response", retryable=True)
                # DashScope uses voice_id in the create response and voice_id in the list.
                profile = item.get("voice_id")
                if not isinstance(profile, str):
                    raise ProviderError("cosyvoice_invalid_response", retryable=True)
                if _belongs(profile, prefix):
                    profiles.add(profile)
            if len(voices) < PAGE_SIZE:
                return profiles
        raise ProviderError("cosyvoice_invalid_response", retryable=True)

    def clone(self, voice_id: str, consent_id: str, sample: bytes, statement: bytes, *,
              locale: str = "en-US", subject_name: str = "", organization: str = "",
              verified: bool = False, allow_create: bool = True,
              before_submit: Callable[[], None] | None = None) -> str:
        if verified is not True or not voice_id or not consent_id:
            raise ProviderError("consent_unverified")
        language = _language(locale)
        quality_check(sample)
        quality_check(statement, min_seconds=1)
        prefix = _prefix(voice_id, consent_id)
        profiles = self._profiles(prefix)
        if len(profiles) > 1:
            raise ProviderError("cosyvoice_enrollment_conflict")
        if profiles:
            return next(iter(profiles))
        if not allow_create:
            raise ProviderError("cosyvoice_enrollment_pending", retryable=True)
        # Send only the voice sample. The separately reviewed consent recording
        # stays on the application server. No public audio URL is created.
        data_url = "data:audio/wav;base64," + base64.b64encode(sample).decode("ascii")
        if before_submit is not None:
            before_submit()
        output = self._transport.enrollment(
            "create_voice", target_model=self._model, prefix=prefix,
            url=data_url, language_hints=[language],
        )
        profile = (output or {}).get("voice_id")
        if not _belongs(profile, prefix) or _model_of(profile) != self._model:
            raise ProviderError("cosyvoice_invalid_response", retryable=True)
        return profile

    def profile_exists(self, profile: str) -> bool:
        _model_of(profile)
        return self._transport.enrollment("query_voice", voice_id=profile) is not None

    def synthesize(self, profile: str, text: str, locale: str, speed: float = 1.0) -> bytes:
        _check_synthesis(profile, text, locale, speed)
        model = _model_of(profile)
        outcome = self._transport.enrollment("query_voice", voice_id=profile)
        if outcome is None:
            raise ProviderError("cosyvoice_voice_missing")
        if outcome.get("status") != "OK":
            raise ProviderError("cosyvoice_voice_not_ready", retryable=True)
        data = self._transport.synthesis(model, profile, text, _language(locale), speed)
        try:
            samples, rate = _pcm(data, MAX_AUDIO_SECONDS)
            _check_signal(samples, rate, min_seconds=0.08)
            if rate != 24_000:
                raise ProviderError("invalid_wav")
        except ProviderError:
            raise ProviderError("cosyvoice_invalid_audio", retryable=True) from None
        return data

    def delete(self, voice_id: str, consent_id: str, profile: str | None = None) -> None:
        prefix = _prefix(voice_id, consent_id)
        if profile and not _belongs(profile, prefix):
            raise ProviderError("cosyvoice_invalid_profile")
        profiles = self._profiles(prefix)
        if profile:
            profiles.add(profile)
        for identifier in sorted(profiles):
            self._transport.enrollment("delete_voice", voice_id=identifier)
            if self._transport.enrollment("query_voice", voice_id=identifier) is not None:
                raise ProviderError("cosyvoice_delete_pending", retryable=True)
        if self._profiles(prefix):
            raise ProviderError("cosyvoice_delete_pending", retryable=True)
