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
import wave

from .core import APIError
from .provider import ProviderError, _pcm, quality_check
from .provider_cosy import MODELS, _DashScopeTransport, _language

SOURCE = Path(__file__).resolve().parents[1] / "seed" / "read_along.json"
DEFAULT_MODEL = "cosyvoice-v2"
DEFAULT_VOICE = "longxiaochun_v2"
MAX_PAGE_BYTES = 3 * 1024 * 1024
ROWS = {"pace", "phrasing", "expression"}


def books():
    return {book["versionID"]: book for book in json.loads(SOURCE.read_text(encoding="utf-8"))}


def _read_json(path, limit):
    with path.open("rb") as file:
        raw = file.read(limit + 1)
    if len(raw) > limit:
        raise ValueError("asset metadata too large")
    return json.loads(raw)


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
            starts, samples = [], array("h")
            for text in page["sentences"]:
                clip = transport.synthesis(model, tone, text, _language(locale), 1.0)
                quality_check(clip, min_seconds=0.1, max_seconds=30)
                data, rate = _pcm(clip, 30)
                if rate != 24_000:
                    raise ValueError("requested 24 kHz but provider returned a different rate")
                starts.append(len(samples) / rate)
                samples.extend(data)
            target = io.BytesIO()
            with wave.open(target, "wb") as wav:
                wav.setparams((1, 2, 24_000, 0, "NONE", "not compressed"))
                wav.writeframes(b"".join(int(sample).to_bytes(2, "little", signed=True) for sample in samples))
            audio = target.getvalue()
            if len(audio) > MAX_PAGE_BYTES:
                raise ValueError("page audio too large")
            (root / f"{index}.wav").write_bytes(audio)
            pages.append({"number": index, "starts": starts, "seconds": len(samples) / 24_000,
                          "sha256": hashlib.sha256(audio).hexdigest()})
        manifest = {"versionId": revision, "provider": "cosyvoice", "model": model,
                    "voice": tone, "locale": locale, "pages": pages}
        (root / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")


def ready_manifest(root, book):
    raw = _read_json(root / "manifest.json", 64 * 1024)
    review = _read_json(root / "review.json", 16 * 1024)
    locale = book["language"]
    if (not isinstance(raw, dict) or raw.get("versionId") != book["versionID"]
            or raw.get("provider") != "cosyvoice" or raw.get("locale") != locale
            or raw.get("model") not in MODELS or not isinstance(raw.get("voice"), str)
            or not re.fullmatch(r"[a-zA-Z][a-zA-Z0-9_-]{2,48}", raw["voice"])):
        raise ValueError("invalid manifest")
    check = hashlib.sha256(json.dumps(raw, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
    if (not isinstance(review, dict) or review.get("manifestSha256") != check
            or review.get("femaleVoice") is not True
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
                or not isinstance(starts, list) or len(starts) != len(content["sentences"])
                or not starts or starts[0] != 0 or not all(isinstance(x, (int, float)) and math.isfinite(x) for x in starts)
                or any(a >= b for a, b in zip(starts, starts[1:]))
                or not isinstance(length, (int, float)) or not starts[-1] < length <= 62):
            raise ValueError("invalid page metadata")
    return {**raw, "releaseId": check}


def page_audio(root, entry):
    with (root / f'{entry["number"]}.wav').open("rb") as file:
        audio = file.read(MAX_PAGE_BYTES + 1)
    if len(audio) > MAX_PAGE_BYTES or hashlib.sha256(audio).hexdigest() != entry["sha256"]:
        raise ValueError("invalid audio checksum")
    samples, rate = _pcm(audio, 62)
    if rate != 24_000 or abs(len(samples) / rate - entry["seconds"]) > 0.05:
        raise ValueError("invalid audio timing")
    return audio


def package(repository, destination):
    if destination.exists():
        raise ValueError("use a new packaging directory for each release")
    # Validate every book before writing a resource bundle.
    releases = {revision: ready_manifest(repository / revision, book) for revision, book in books().items()}
    material = {revision: [page_audio(repository / revision, item) for item in manifest["pages"]]
                for revision, manifest in releases.items()}
    destination.mkdir(parents=True)
    for revision, manifest in releases.items():
        folder = destination / revision
        folder.mkdir()
        (folder / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
        for index, audio in enumerate(material[revision], 1):
            (folder / f"{index}.wav").write_bytes(audio)


def handle(actor, method, path, query):
    if method != "GET":
        return None
    match = re.fullmatch(r"/read-along/device-narration/([0-9a-f-]{36})/(manifest|[1-9][0-9]?)", path)
    if not match:
        return None
    revision, tail = match.groups()
    base = os.environ.get("LEVELTALES_DEVICE_NARRATION_DIR")
    book = books().get(revision)
    if not actor["family"] or not book or not base:
        raise APIError(404, "device_narration_unavailable")
    root = Path(base) / revision
    try:
        manifest = ready_manifest(root, book)
        if tail == "manifest" and not query:
            return 200, manifest
        if tail.isdecimal() and query == {"release": manifest["releaseId"]} and int(tail) <= len(manifest["pages"]):
            return 200, page_audio(root, manifest["pages"][int(tail) - 1])
    except (OSError, ValueError, TypeError, ProviderError):
        pass
    raise APIError(404, "device_narration_unavailable")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="operation", required=True)
    generate = commands.add_parser("generate")
    generate.add_argument("destination", type=Path)
    generate.add_argument("--confirm-paid-synthesis", required=True, action="store_true")
    audit = commands.add_parser("review-digest")
    audit.add_argument("manifest", type=Path)
    pack = commands.add_parser("package")
    pack.add_argument("repository", type=Path)
    pack.add_argument("destination", type=Path)
    args = parser.parse_args()
    if args.operation == "review-digest":
        raw = _read_json(args.manifest, 64 * 1024)
        print(hashlib.sha256(json.dumps(raw, sort_keys=True, separators=(",", ":")).encode()).hexdigest())
        return
    if args.operation == "package":
        package(args.repository, args.destination)
        return
    key = os.environ.get("DASHSCOPE_API_KEY")
    if not key:
        parser.error("configure DASHSCOPE_API_KEY on the server")
    voices = {"zh-CN": os.environ.get("LEVELTALES_DEVICE_NARRATION_ZH_VOICE", DEFAULT_VOICE),
              "en-US": os.environ.get("LEVELTALES_DEVICE_NARRATION_EN_VOICE", DEFAULT_VOICE)}
    build(args.destination, transport=_DashScopeTransport(key),
          model=os.environ.get("LEVELTALES_DEVICE_NARRATION_MODEL", DEFAULT_MODEL), voices=voices)


if __name__ == "__main__":
    main()
