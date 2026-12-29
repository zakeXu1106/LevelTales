"""Voice cloning and page narration. The default provider runs entirely on this machine."""
from __future__ import annotations

import hashlib
import http.client
import io
import json
import math
import os
import re
import sys
import uuid
import wave
from array import array
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Protocol
from urllib.parse import urlsplit
from xml.etree import ElementTree as ET


class ProviderError(Exception):
    """A code safe to return to a client. Never expose upstream response bodies."""

    def __init__(self, code: str, retryable: bool = False):
        super().__init__(code)
        self.code = code
        self.retryable = retryable


class VoiceCloneProvider(Protocol):
    def clone(self, voice_id: str, consent_id: str, sample: bytes, statement: bytes, *,
              locale: str = "en-US", subject_name: str = "", organization: str = "",
              verified: bool = False) -> str: ...

    def delete(self, voice_id: str, consent_id: str) -> None: ...


class SpeechSynthesisProvider(Protocol):
    def synthesize(self, profile: str, text: str, locale: str, speed: float = 1.0) -> bytes: ...


def _pcm(data: bytes, max_seconds: float) -> tuple[array, int]:
    try:
        with wave.open(io.BytesIO(data), "rb") as reader:
            rate, frames = reader.getframerate(), reader.getnframes()
            if (reader.getnchannels() != 1 or reader.getsampwidth() != 2
                    or not 16_000 <= rate <= 48_000 or reader.getcomptype() != "NONE"):
                raise ProviderError("invalid_wav")
            if not 0 < frames <= rate * max_seconds:
                raise ProviderError("sample_duration")
            raw = reader.readframes(frames)
            if len(raw) != frames * 2:
                raise ProviderError("invalid_wav")
    except (wave.Error, EOFError, ValueError, TypeError, OverflowError):
        raise ProviderError("invalid_wav") from None
    samples = array("h", raw)
    if sys.byteorder != "little":
        samples.byteswap()
    return samples, rate


def quality_check(data: bytes, min_seconds: float = 10, max_seconds: float = 60) -> float:
    """Check PCM integrity, active duration, clipping and excessive high-frequency noise.

    This signal screen cannot establish the speaker's age, identity, words or count.
    """
    if not isinstance(data, bytes) or len(data) > 48_000 * 2 * max_seconds + 65_536:
        raise ProviderError("invalid_wav")
    samples, rate = _pcm(data, max_seconds)
    return _check_signal(samples, rate, min_seconds)


def _check_signal(samples, rate, min_seconds):
    if len(samples) < min_seconds * rate:
        raise ProviderError("sample_duration")
    active = clipped = crossings = 0
    window = rate // 50
    for start in range(0, len(samples), window):
        frame = samples[start:start + window]
        power = sum(value * value for value in frame) / len(frame)
        if power < 160**2:
            continue
        active += len(frame)
        clipped += sum(abs(value) >= 32_600 for value in frame)
        crossings += sum((a < 0) != (b < 0) for a, b in zip(frame, frame[1:]))
    if active == 0:
        raise ProviderError("sample_silent")
    if clipped / active > 0.01:
        raise ProviderError("sample_clipped")
    if crossings * rate / active > 7_000:
        raise ProviderError("sample_noise")
    if active < rate * min_seconds:
        raise ProviderError("sample_duration")
    return len(samples) / rate


def _tone(seconds: float, frequency: int) -> bytes:
    rate = 16_000
    # A short, repeating musical pulse. No microphone data contributes to this sound.
    period = array("h", (
        round(4_000 * math.sin(math.tau * frequency * i / rate)
              * (0.65 - 0.35 * math.cos(math.tau * i / rate)))
        for i in range(rate)
    ))
    if sys.byteorder != "little":
        period.byteswap()
    size = round(seconds * rate) * 2
    pcm = (period.tobytes() * math.ceil(seconds))[:size]
    output = io.BytesIO()
    with wave.open(output, "wb") as writer:
        writer.setparams((1, 2, rate, 0, "NONE", "not compressed"))
        writer.writeframes(pcm)
    return output.getvalue()


def fixture_recording(seconds: float = 12) -> bytes:
    """Generate a non-human sample for integration tests and local demonstrations."""
    if not 0 < seconds <= 60:
        raise ValueError("Expected an audio fixture of up to 60 seconds")
    return _tone(seconds, 320)


class FakeProvider:
    name = "fixture"

    def clone(self, voice_id: str, consent_id: str, sample: bytes, statement: bytes, *,
              locale: str = "en-US", subject_name: str = "", organization: str = "",
              verified: bool = False) -> str:
        # A fixture profile never learns or retains anyone's voice.
        return "fixture-" + str(uuid.uuid5(uuid.NAMESPACE_OID, voice_id + ":" + consent_id))

    def synthesize(self, profile: str, text: str, locale: str, speed: float = 1.0) -> bytes:
        _check_synthesis(profile, text, locale, speed)
        digest = hashlib.sha256((profile + "\0" + locale + "\0" + text).encode()).digest()
        return _tone(0.8 / speed, 300 + digest[0])

    def delete(self, voice_id: str, consent_id: str) -> None:
        pass  # No vendor resources exist for fixtures.


def _check_synthesis(profile: str, text: str, locale: str, speed: float) -> None:
    if (locale not in ("en-US", "zh-CN") or not isinstance(speed, (float, int))
            or not 0.75 <= speed <= 1.25 or not isinstance(text, str)
            or not 0 < len(text.strip()) <= 3_000 or not profile
            or any(ord(ch) < 32 and ch not in "\n\r\t" for ch in text)):
        raise ProviderError("invalid_synthesis")


@dataclass(frozen=True)
class AzureConfig:
    region: str
    project: str
    key: str = field(repr=False)
    # Admission to the selected Personal Voice region/project and explicit approval
    # for expenditure are separate from membership in a household.
    approved: bool = False


@dataclass(frozen=True)
class Enrollment:
    voice_id: str
    consent_id: str
    sample_hash: str
    statement_hash: str
    locale: str
    subject_name: str = field(repr=False)
    organization: str = field(repr=False)


def _https(method: str, url: str, headers: dict, data: bytes | None) -> tuple[int, bytes]:
    # An explicit HTTPS connection does not forward subscription keys on redirects.
    parsed = urlsplit(url)
    conn = http.client.HTTPSConnection(parsed.hostname, timeout=20)
    try:
        conn.request(method, parsed.path + ("?" + parsed.query if parsed.query else ""),
                     body=data, headers=headers)
        reply = conn.getresponse()
        limit = 16 * 1024 * 1024
        body = reply.read(limit + 1)
        if len(body) > limit:
            raise OSError("upstream response too large")
        return reply.status, body
    finally:
        conn.close()


def _multipart(fields: dict[str, str], audio: bytes) -> tuple[str, bytes]:
    boundary = "lt-" + uuid.uuid4().hex
    pieces = []
    for name, value in fields.items():
        pieces.append(f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n'.encode()
                      + value.encode("utf-8") + b"\r\n")
    pieces.extend([
        (f'--{boundary}\r\nContent-Disposition: form-data; name="audiodata"; filename="audio.wav"\r\n'
         "Content-Type: audio/wav\r\n\r\n").encode(), audio, f"\r\n--{boundary}--\r\n".encode()
    ])
    return f"multipart/form-data; boundary={boundary}", b"".join(pieces)


class AzureSpeechProvider:
    """Server-side adapter for one pre-provisioned Personal Voice project.

    reserve(operation, units) reserves the approved upper-bound cost *before* POST.
    attest(enrollment) checks a trusted review of the exact samples, consent, locale,
    named speaker and organization. An app-provided checkbox is insufficient.
    """

    name = "azure"

    def __init__(self, config: AzureConfig, *, reserve: Callable[[str, int], bool],
                 attest: Callable[[Enrollment], bool], transport: Callable = _https):
        if (not config.approved or not config.key or not re.fullmatch(r"[a-z0-9]{2,32}", config.region)
                or not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", config.project)
                or not callable(reserve) or not callable(attest)):
            raise ProviderError("provider_disabled")
        self.config = config
        self._reserve = reserve
        self._attest = attest
        self._transport = transport

    def _resource(self, collection: str, identifier: str) -> str:
        try:
            canonical = str(uuid.UUID(identifier))
        except (ValueError, TypeError, AttributeError):
            raise ProviderError("invalid_resource_id") from None
        return (f"https://{self.config.region}.api.cognitive.microsoft.com/customvoice/"
                f"{collection}/{canonical}?api-version=2026-01-01")

    def _request(self, method: str, url: str, headers: dict | None = None, body: bytes | None = None,
                 *, missing_ok: bool = False, synthesis: bool = False) -> bytes | None:
        headers = {**(headers or {}), "Ocp-Apim-Subscription-Key": self.config.key}
        try:
            status, data = self._transport(method, url, headers, body)
        except (OSError, http.client.HTTPException):
            raise ProviderError("outcome_unknown" if synthesis else "provider_unavailable",
                                retryable=not synthesis) from None
        if missing_ok and status == 404:
            return None
        if status in (401, 403):
            raise ProviderError("provider_denied")
        if status == 429:
            raise ProviderError("provider_throttled", retryable=True)
        if status >= 500 or status == 408:
            raise ProviderError("outcome_unknown" if synthesis else "provider_unavailable",
                                retryable=not synthesis)
        if status == 409 and method == "POST" and not synthesis:
            raise ProviderError("provider_pending", retryable=True)
        if not 200 <= status < 300:
            raise ProviderError("provider_rejected")
        return data

    def _create_or_read(self, collection: str, identifier: str, fields: dict[str, str],
                        audio: bytes) -> dict:
        url = self._resource(collection, identifier)
        raw = self._request("GET", url, missing_ok=True)
        if raw is None:
            if not self._reserve(collection, 1):
                raise ProviderError("budget_exhausted")
            media_type, data = _multipart(fields, audio)
            raw = self._request("POST", url, {"Content-Type": media_type}, data)
        if not raw:
            raise ProviderError("provider_pending", retryable=True)
        try:
            resource = json.loads(raw)
        except (ValueError, UnicodeDecodeError):
            raise ProviderError("provider_bad_response") from None
        if not isinstance(resource, dict) or resource.get("id") != str(uuid.UUID(identifier)):
            raise ProviderError("provider_bad_response")
        if resource.get("projectId") != self.config.project:
            raise ProviderError("provider_denied")
        if collection == "personalvoices" and resource.get("consentId") != fields["consentId"]:
            raise ProviderError("provider_denied")
        status = resource.get("status")
        if status in {"NotStarted", "Queued", "Running", "InProgress"}:
            raise ProviderError("provider_pending", retryable=True)
        if status != "Succeeded":
            raise ProviderError("provider_rejected")
        return resource

    def clone(self, voice_id: str, consent_id: str, sample: bytes, statement: bytes, *,
              locale: str = "en-US", subject_name: str = "", organization: str = "",
              verified: bool = False) -> str:
        if (not verified or not subject_name.strip() or not organization.strip()
                or locale not in {"en-US", "zh-CN"}):
            raise ProviderError("verification_required")
        enrollment = Enrollment(voice_id, consent_id, hashlib.sha256(sample).hexdigest(),
                                hashlib.sha256(statement).hexdigest(), locale, subject_name, organization)
        if not self._attest(enrollment):
            raise ProviderError("verification_required")
        quality_check(sample)
        quality_check(statement, min_seconds=1)
        self._create_or_read("consents", consent_id, {
            "projectId": self.config.project, "voiceTalentName": subject_name,
            "companyName": organization, "locale": locale
        }, statement)
        voice = self._create_or_read("personalvoices", voice_id, {
            "projectId": self.config.project, "consentId": consent_id
        }, sample)
        profile = voice.get("speakerProfileId")
        if not isinstance(profile, str) or not profile:
            raise ProviderError("provider_bad_response")
        return profile

    def synthesize(self, profile: str, text: str, locale: str, speed: float = 1.0) -> bytes:
        _check_synthesis(profile, text, locale, speed)
        speak = ET.Element("speak", {"version": "1.0", "xml:lang": locale,
                           "xmlns": "http://www.w3.org/2001/10/synthesis",
                           "xmlns:mstts": "http://www.w3.org/2001/mstts"})
        voice = ET.SubElement(speak, "voice", name="DragonLatestNeural")
        ET.SubElement(voice, "mstts:ttsembedding", speakerProfileId=profile)
        expression = ET.SubElement(voice, "mstts:express-as", style="Prompt")
        lang = ET.SubElement(expression, "lang", {"xml:lang": locale})
        if speed != 1.0:
            lang = ET.SubElement(lang, "prosody", rate=f"{speed * 100:.0f}%")
        lang.text = text
        if not self._reserve("tts_characters", len(text)):
            raise ProviderError("budget_exhausted")
        raw = self._request("POST", f"https://{self.config.region}.tts.speech.microsoft.com/cognitiveservices/v1",
                            {"Content-Type": "application/ssml+xml",
                             "X-Microsoft-OutputFormat": "riff-24khz-16bit-mono-pcm",
                             "User-Agent": "LevelTales"}, ET.tostring(speak, encoding="utf-8"), synthesis=True)
        # Even a malformed 2xx response may already have incurred a charge.
        try:
            _pcm(raw or b"", 300)
        except ProviderError:
            raise ProviderError("outcome_unknown") from None
        return raw

    def delete(self, voice_id: str, consent_id: str) -> None:
        # Acknowledgement is insufficient for an async cleanup. Repeat checks by
        # stable resource ID until the provider confirms each object is absent.
        for collection, identifier in (("personalvoices", voice_id), ("consents", consent_id)):
            url = self._resource(collection, identifier)
            if self._request("GET", url, missing_ok=True) is not None:
                self._request("DELETE", url, missing_ok=True)
                if self._request("GET", url, missing_ok=True) is not None:
                    raise ProviderError("provider_pending", retryable=True)


def configured_voice_provider():
    return os.environ.get("LEVELTALES_VOICE_PROVIDER", "fixture")


def get_provider(*, name: str | None = None, config: AzureConfig | None = None, reserve=None, attest=None):
    """Loading secrets alone cannot authorize paid calls or a new speaker."""
    selection = configured_voice_provider() if name is None else name
    if selection == "fixture":
        return FakeProvider()
    if selection == "cosyvoice" and configured_voice_provider() == selection:
        from .provider_cosy import CosyVoiceProvider
        return CosyVoiceProvider.from_environment()
    if selection != "azure" or config is None:
        raise ProviderError("provider_disabled")
    return AzureSpeechProvider(config, reserve=reserve, attest=attest)
