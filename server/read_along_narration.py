"""Build and serve a reviewed edition of the bundled stories' system narration."""
from array import array
import argparse
import hashlib
import io
import json
import math
import os
from pathlib import Path
import re
import subprocess
import wave

from . import voice_roles
from .core import APIError, read_along_books
from .provider import ProviderError, _pcm, quality_check
from .provider_cosy import MODELS, _DashScopeTransport, _language

DEFAULT_MODEL = "cosyvoice-v2"
DEFAULT_VOICE = "longxiaochun_v2"
MAX_PAGE_BYTES = 3 * 1024 * 1024
PAGE_RECIPE = "pcm24k-sentence-normalize-v2"
ROWS = {"pace", "phrasing", "expression"}


def books():
    # Do not send the recorded collections through the paid system-voice renderer.
    return {book["versionID"]: book for book in read_along_books() if "reader" not in book}


def _read_json(path, limit):
    with path.open("rb") as file:
        raw = file.read(limit + 1)
    if len(raw) > limit:
        raise ValueError("asset metadata too large")
    return json.loads(raw)


def render_page(transport, model, tone, locale, sentences, *, rate_factor=1.0):
    starts, samples = [], array("h")
    for text in sentences:
        clip = transport.synthesis(model, tone, text, _language(locale), rate_factor)
        quality_check(clip, min_seconds=0.1, max_seconds=30)
        data, rate = _pcm(clip, 30)
        if rate != 24_000:
            raise ValueError("provider must return 24 kHz audio")
        start, end = 0, len(data)
        while start < end and abs(data[start]) < 120: start += 1
        while end > start and abs(data[end-1]) < 120: end -= 1
        data = data[max(0,start-960):min(len(data),end+1440)]
        peak = max(map(abs, data), default=1)
        gain = min(1.5, 22_000 / max(1, peak))
        if samples:
            samples.extend([0] * 2160)
        starts.append(len(samples) / rate)
        samples.extend(round(value * gain) for value in data)
    samples.extend([0] * 10_800)  # 450 ms between pages.
    target = io.BytesIO()
    with wave.open(target, "wb") as wav:
        wav.setparams((1, 2, 24_000, 0, "NONE", "not compressed"))
        wav.writeframes(b"".join(int(sample).to_bytes(2, "little", signed=True) for sample in samples))
    audio = target.getvalue()
    if not starts or len(audio) > MAX_PAGE_BYTES:
        raise ValueError("invalid page audio")
    return audio, starts, len(samples) / 24_000


def render_whole_page(transport, selection, locale, sentences):
    text = ("" if locale == "zh-CN" else " ").join(sentences)
    audio, _, duration = render_page(transport, selection["model"], selection["voice_id"], locale,
                                     [text], rate_factor=selection["rate"])
    # No sentence offsets in this transport. Never invent word/sentence timestamps.
    return audio, [], duration


def build_role(destination, transport, revision, variant):
    book = books()[revision]
    meta = voice_roles.metadata(book)
    selected = voice_roles.variant(voice_roles.registry(), variant, meta["language"])
    root = destination / revision / variant
    root.mkdir(parents=True, exist_ok=True)
    cache = destination / ".whole-pages"
    cache.mkdir(exist_ok=True)
    pages = []
    for index, page in enumerate(book["pages"], 1):
        key = voice_roles.cache_key(book["id"], f"p{index}", page["sentences"], selected,
                                    meta["emotion"], book["language"])
        cached = cache / (key + ".wav")
        if not cached.exists():
            audio, _, _ = render_whole_page(transport, selected, book["language"], page["sentences"])
            temp = cached.with_suffix(".tmp")
            temp.write_bytes(audio)
            temp.replace(cached)
        audio = cached.read_bytes()
        samples, rate = _pcm(audio, 62)
        if rate != 24_000:
            raise ValueError("invalid cached sample rate")
        (root / f"{index}.wav").write_bytes(audio)
        pages.append({"number": index, "starts": [], "seconds": len(samples)/rate,
                      "sha256": hashlib.sha256(audio).hexdigest(), "cacheKey": key})
    manifest = {"versionId": revision, "provider": "cosyvoice", "model": selected["model"],
                "voice": selected["voice_id"], "locale": book["language"], "recipe": voice_roles.RECIPE,
                "variant": variant, "selection": selected, "pageOnly": True, "pages": pages}
    (root / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")


def build(destination, *, transport, model, voices):
    if destination.exists():
        raise ValueError("use a new destination for each candidate edition")
    if model not in MODELS:
        raise ValueError("unsupported CosyVoice model")
    if any(not re.fullmatch(r"[a-zA-Z][a-zA-Z0-9_-]{2,48}", voice) for voice in voices.values()):
        raise ValueError("invalid system voice name")
    destination.mkdir(parents=True)
    for revision, book in books().items():
        locale = book["language"]
        tone = voices[locale]
        root = destination / revision
        root.mkdir()
        pages = []
        for index, page in enumerate(book["pages"], 1):
            audio, starts, seconds = render_page(transport, model, tone, locale, page["sentences"])
            (root / f"{index}.wav").write_bytes(audio)
            pages.append({"number": index, "starts": starts, "seconds": seconds,
                          "sha256": hashlib.sha256(audio).hexdigest()})
        manifest = {"versionId": revision, "provider": "cosyvoice", "model": model,
                    "voice": tone, "locale": locale, "recipe": PAGE_RECIPE, "speed": 1, "pages": pages}
        (root / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")


def ready_manifest(root, book, variant=None):
    raw = _read_json(root / "manifest.json", 64 * 1024)
    review = _read_json(root / "review.json", 16 * 1024)
    locale = book["language"]
    if (not isinstance(raw, dict) or raw.get("versionId") != book["versionID"]
            or raw.get("provider") != "cosyvoice" or raw.get("locale") != locale
            or raw.get("model") not in MODELS or not isinstance(raw.get("voice"), str)
            or not re.fullmatch(r"[a-zA-Z][a-zA-Z0-9_-]{2,48}", raw["voice"])):
        raise ValueError("invalid manifest")
    if raw.get("variant") != variant:
        raise ValueError("wrong voice variant")
    if variant:
        config = voice_roles.registry()
        selected = voice_roles.variant(config, variant, voice_roles.metadata(book)["language"])
        if (config.get("reviewed") is not True or raw.get("selection") != selected or
                raw["voice"] != selected["voice_id"] or raw["model"] != selected["model"] or
                raw.get("recipe") != voice_roles.RECIPE or raw.get("pageOnly") is not True):
            raise ValueError("unreviewed or stale role")
    check = hashlib.sha256(json.dumps(raw, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    if (not isinstance(review, dict) or review.get("manifestSha256") != check
            or review.get("roleApproved" if variant else "femaleVoice") is not True
            or sum(review.get(item) is True for item in ROWS) < 2):
        raise ValueError("review required")
    if not isinstance(raw.get("pages"), list) or len(raw["pages"]) != len(book["pages"]):
        raise ValueError("invalid page count")
    for index, (item, content) in enumerate(zip(raw["pages"], book["pages"]), 1):
        if not isinstance(item, dict):
            raise ValueError("invalid page")
        starts = item.get("starts")
        length = item.get("seconds")
        if (item.get("number") != index or not isinstance(item.get("sha256"), str)
                or not re.fullmatch(r"[a-f0-9]{64}", item["sha256"])
                or not isinstance(starts, list) or not isinstance(length, (int, float)) or not 0 < length <= 62):
            raise ValueError("invalid page metadata")
        if variant:
            if starts:
                raise ValueError("whole-page edition cannot claim sentence offsets")
        elif (len(starts) != len(content["sentences"]) or not starts or starts[0] != 0
              or not all(isinstance(x, (int, float)) and math.isfinite(x) for x in starts)
              or any(a >= b for a, b in zip(starts, starts[1:])) or not starts[-1] < length):
            raise ValueError("invalid sentence timing")
    if book.get("longBedtime"):
        validate_bedtime_duration(raw["pages"])
    return {**raw, "releaseId": check}


def validate_bedtime_duration(pages):
    if not 300 <= sum(page["seconds"] for page in pages) <= 600:
        raise ValueError("bedtime story must run for 5–10 minutes at normal speed")


def page_audio(root, entry):
    with (root / f'{entry["number"]}.wav').open("rb") as file:
        audio = file.read(MAX_PAGE_BYTES + 1)
    if len(audio) > MAX_PAGE_BYTES or hashlib.sha256(audio).hexdigest() != entry["sha256"]:
        raise ValueError("invalid audio checksum")
    samples, rate = _pcm(audio, 62)
    if rate != 24_000 or abs(len(samples) / rate - entry["seconds"]) > 0.05:
        raise ValueError("invalid audio timing")
    return audio


def encode_aac(data, seconds):
    result = subprocess.run(["ffmpeg", "-v", "error", "-f", "wav", "-i", "pipe:0",
                             "-af", "loudnorm=I=-18:LRA=7:TP=-2", "-ar", "24000", "-ac", "1",
                             "-c:a", "aac", "-b:a", "64k", "-movflags", "frag_keyframe+empty_moov",
                             "-f", "mp4", "pipe:1"],
                            input=data, capture_output=True, check=True, timeout=90).stdout
    measured = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=sample_rate,channels,duration",
                                "-of", "json", "pipe:0"], input=result, capture_output=True, check=True, timeout=30)
    stream = json.loads(measured.stdout)["streams"][0]
    if (not 8 < len(result) <= MAX_PAGE_BYTES or result[4:8] != b"ftyp"
            or stream["sample_rate"] != "24000" or stream["channels"] != 1
            or abs(float(stream["duration"]) - seconds) > 0.12):
        raise ValueError("AAC changes the approved timing")
    return result


def package_role(repository, destination, revision, variant):
    """Pack the chosen default only. Other editions stay on the download service."""
    book = books()[revision]
    voice_roles.variant(voice_roles.registry(), variant, voice_roles.metadata(book)["language"])
    root = repository / revision / variant
    manifest = ready_manifest(root, book, variant)
    tracks = []
    for page in manifest["pages"]:
        encoded = encode_aac(page_audio(root, page), page["seconds"])
        tracks.append(encoded)
        page.update(format="aac", sha256=hashlib.sha256(encoded).hexdigest())
    folder = destination / revision / variant
    folder.mkdir(parents=True, exist_ok=False)
    for number, data in enumerate(tracks, 1):
        (folder / f"{number}.m4a").write_bytes(data)
    (folder / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")


def package(repository, destination, *, audio_format="aac"):
    if destination.exists():
        raise ValueError("use a new packaging directory for each release")
    # Validate every book before writing a resource bundle.
    releases = {revision: ready_manifest(repository / revision, book) for revision, book in books().items()}
    material = {revision: [page_audio(repository / revision, item) for item in manifest["pages"]]
                for revision, manifest in releases.items()}
    if audio_format == "aac":
        for revision, manifest in releases.items():
            tracks = material[revision]
            for index, meta in enumerate(manifest["pages"]):
                output = encode_aac(tracks[index], meta["seconds"])
                tracks[index] = output
                meta.update(format="aac", sha256=hashlib.sha256(output).hexdigest())
    extension = "m4a" if audio_format == "aac" else "wav"
    destination.mkdir(parents=True)
    for revision, manifest in releases.items():
        folder = destination / revision
        folder.mkdir()
        (folder / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
        for index, audio in enumerate(material[revision], 1):
            (folder / f"{index}.{extension}").write_bytes(audio)


def handle(actor, method, path, query):
    if method != "GET":
        return None
    match = re.fullmatch(r"/read-along/device-narration/([0-9a-f-]{36})/(?:([a-z_-]{3,40})/)?(manifest|[1-9][0-9]?)", path)
    if not match:
        return None
    revision, variant, tail = match.groups()
    base = os.environ.get("LEVELTALES_DEVICE_NARRATION_DIR")
    book = books().get(revision)
    if not actor["family"] or not book or not base:
        raise APIError(404, "device_narration_unavailable")
    root = Path(base) / revision / (variant or "")
    try:
        manifest = ready_manifest(root, book, variant)
        if tail == "manifest" and not query:
            return 200, manifest
        if tail.isdecimal() and query == {"release": manifest["releaseId"]} and int(tail) <= len(manifest["pages"]):
            return 200, page_audio(root, manifest["pages"][int(tail) - 1])
    except (OSError, ValueError, TypeError, KeyError, ProviderError):
        pass
    raise APIError(404, "device_narration_unavailable")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="operation", required=True)
    generate = commands.add_parser("generate")
    generate.add_argument("destination", type=Path)
    generate.add_argument("--confirm-paid-synthesis", required=True, action="store_true")
    role = commands.add_parser("generate-role")
    role.add_argument("destination", type=Path)
    role.add_argument("revision", choices=books())
    role.add_argument("variant")
    role.add_argument("--confirm-paid-synthesis", required=True, action="store_true")
    default = commands.add_parser("package-role")
    default.add_argument("repository", type=Path)
    default.add_argument("destination", type=Path)
    default.add_argument("revision", choices=books())
    default.add_argument("variant")
    audit = commands.add_parser("review-digest")
    audit.add_argument("manifest", type=Path)
    pack = commands.add_parser("package")
    pack.add_argument("repository", type=Path)
    pack.add_argument("destination", type=Path)
    pack.add_argument("--format", choices=("aac", "wav"), default="aac")
    args = parser.parse_args()
    if args.operation == "review-digest":
        raw = _read_json(args.manifest, 64 * 1024)
        print(hashlib.sha256(json.dumps(raw, sort_keys=True, separators=(",", ":")).encode()).hexdigest())
        return
    if args.operation == "package-role":
        package_role(args.repository, args.destination, args.revision, args.variant)
        return
    if args.operation == "package":
        package(args.repository, args.destination, audio_format=args.format)
        return
    key = os.environ.get("DASHSCOPE_API_KEY")
    if not key:
        parser.error("configure DASHSCOPE_API_KEY on the server")
    if args.operation == "generate-role":
        build_role(args.destination, _DashScopeTransport(key), args.revision, args.variant)
        return
    voices = {"zh-CN": os.environ.get("LEVELTALES_DEVICE_NARRATION_ZH_VOICE", DEFAULT_VOICE),
              "en-US": os.environ.get("LEVELTALES_DEVICE_NARRATION_EN_VOICE", DEFAULT_VOICE)}
    build(args.destination, transport=_DashScopeTransport(key),
          model=os.environ.get("LEVELTALES_DEVICE_NARRATION_MODEL", DEFAULT_MODEL), voices=voices)


if __name__ == "__main__":
    main()
