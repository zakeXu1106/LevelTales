#!/usr/bin/env python3
"""Generate Chinese bedtime read-along .m4a narration using Google Gemini TTS.

Uses only the Python standard library plus local ffmpeg/ffprobe.
Reads GEMINI_API_KEY from the environment and never logs it.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

DEFAULT_MODEL = "gemini-2.5-flash-preview-tts"
DEFAULT_VOICE = "Sulafat"
DEFAULT_FOLDER = "Trip"
RETRY_DELAYS = [5, 10, 20, 30, 45]
API_URL_TEMPLATE = (
    "https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent"
)

STYLE_INSTRUCTION = (
    "请用温柔、轻柔、略慢的中文睡前讲故事语气，"
    "像妈妈或姐姐给3到5岁小朋友讲绘本一样自然朗读下面这段原文。"
    "严格逐字朗读，不要增删任何字，不要加任何开场白、旁白说明或结束语：\n\n"
)


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def probe_audio(path: Path) -> dict | None:
    """Return audio stream metadata via ffprobe, or None if invalid."""
    if not path.is_file() or path.stat().st_size < 512:
        return None
    cmd = [
        "ffprobe",
        "-v",
        "error",
        "-show_entries",
        "format=duration,size,bit_rate:stream=codec_name,sample_rate,channels",
        "-of",
        "json",
        str(path),
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        return None
    try:
        info = json.loads(res.stdout)
    except json.JSONDecodeError:
        return None
    streams = info.get("streams") or []
    fmt = info.get("format") or {}
    if not streams or not fmt.get("duration"):
        return None
    duration = float(fmt["duration"])
    if duration <= 0.3:
        return None
    return {
        "duration": duration,
        "size": int(fmt.get("size") or path.stat().st_size),
        "codec": streams[0].get("codec_name", ""),
        "sample_rate": int(streams[0].get("sample_rate") or 0),
        "channels": int(streams[0].get("channels") or 0),
    }


def detect_mean_volume_db(path: Path) -> float | None:
    """Return mean_volume in dB using ffmpeg volumedetect, or None if unreadable."""
    cmd = [
        "ffmpeg",
        "-v",
        "info",
        "-i",
        str(path),
        "-af",
        "volumedetect",
        "-f",
        "null",
        "-",
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    m = re.search(r"mean_volume:\s*(-?\d+(?:\.\d+)?)\s*dB", res.stderr)
    return float(m.group(1)) if m else None


def call_gemini_tts(
    api_key: str,
    model: str,
    voice: str,
    text: str,
    timeout: int = 120,
) -> tuple[bytes, str]:
    """Call Gemini TTS REST API with exponential backoff on 429/5xx/transient errors."""
    url = API_URL_TEMPLATE.format(model=model)
    payload = {
        "contents": [
            {
                "parts": [
                    {
                        "text": f"{STYLE_INSTRUCTION}{text}",
                    }
                ]
            }
        ],
        "generationConfig": {
            "responseModalities": ["AUDIO"],
            "speechConfig": {
                "voiceConfig": {
                    "prebuiltVoiceConfig": {
                        "voiceName": voice,
                    }
                }
            },
        },
    }
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")

    last_error: Exception | None = None
    max_attempts = len(RETRY_DELAYS) + 1

    for attempt in range(1, max_attempts + 1):
        req = urllib.request.Request(
            url,
            data=body,
            headers={
                "Content-Type": "application/json",
                "x-goog-api-key": api_key,
            },
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                raw_json = resp.read().decode("utf-8")
            data = json.loads(raw_json)
            audio_bytes, mime_type = extract_audio_part(data)
            if audio_bytes:
                return audio_bytes, mime_type
            raise RuntimeError(
                f"Gemini TTS response contained no audio inlineData (finishReason={extract_finish_reason(data)})"
            )
        except urllib.error.HTTPError as exc:
            err_body = ""
            try:
                err_body = exc.read().decode("utf-8", errors="replace")[:500]
            except Exception:
                pass
            last_error = RuntimeError(f"HTTP {exc.code}: {err_body}")
            retryable = exc.code == 429 or 500 <= exc.code < 600
            if not retryable or attempt == max_attempts:
                raise last_error from exc
            wait_s = RETRY_DELAYS[attempt - 1]
            retry_after = exc.headers.get("Retry-After") if exc.headers else None
            if retry_after and retry_after.isdigit():
                wait_s = max(wait_s, int(retry_after))
            print(
                f"  [retry {attempt}/{len(RETRY_DELAYS)}] HTTP {exc.code}, sleeping {wait_s}s...",
                file=sys.stderr,
                flush=True,
            )
            time.sleep(wait_s)
        except (urllib.error.URLError, TimeoutError, RuntimeError, json.JSONDecodeError) as exc:
            last_error = exc
            if attempt == max_attempts:
                raise
            wait_s = RETRY_DELAYS[attempt - 1]
            print(
                f"  [retry {attempt}/{len(RETRY_DELAYS)}] {exc}, sleeping {wait_s}s...",
                file=sys.stderr,
                flush=True,
            )
            time.sleep(wait_s)

    raise RuntimeError(f"Failed after {max_attempts} attempts: {last_error}")


def extract_finish_reason(data: dict) -> str:
    candidates = data.get("candidates") or []
    if not candidates:
        return "NO_CANDIDATES"
    return str(candidates[0].get("finishReason", "UNKNOWN"))


def extract_audio_part(data: dict) -> tuple[bytes, str]:
    candidates = data.get("candidates") or []
    for cand in candidates:
        content = cand.get("content") or {}
        for part in content.get("parts") or []:
            inline = part.get("inlineData") or part.get("inline_data")
            if not inline:
                continue
            b64 = inline.get("data")
            mime = inline.get("mimeType") or inline.get("mime_type") or "audio/L16;codec=pcm;rate=24000"
            if b64:
                return base64.b64decode(b64), mime
    return b"", ""


def transcode_to_m4a(audio_bytes: bytes, mime_type: str, out_path: Path) -> None:
    """Convert raw PCM or container audio bytes into iOS-friendly 24kHz mono 64kbps AAC .m4a."""
    out_path.parent.mkdir(parents=True, exist_ok=True)
    mime_lower = mime_type.lower()

    is_raw_pcm = "audio/l16" in mime_lower or "audio/pcm" in mime_lower
    rate = 24000
    channels = 1
    if is_raw_pcm:
        m_rate = re.search(r"rate=(\d+)", mime_lower)
        if m_rate:
            rate = int(m_rate.group(1))
        m_ch = re.search(r"channels=(\d+)", mime_lower)
        if m_ch:
            channels = int(m_ch.group(1))

    suffix = ".pcm" if is_raw_pcm else ".audio"
    tmp_out = out_path.with_suffix(".tmp.m4a")

    with tempfile.NamedTemporaryFile(suffix=suffix, delete=False) as tf:
        tf.write(audio_bytes)
        tmp_in = Path(tf.name)

    try:
        cmd = ["ffmpeg", "-y", "-v", "error"]
        if is_raw_pcm:
            cmd += ["-f", "s16le", "-ar", str(rate), "-ac", str(channels)]
        cmd += [
            "-i",
            str(tmp_in),
            "-c:a",
            "aac",
            "-b:a",
            "64k",
            "-ar",
            "24000",
            "-ac",
            "1",
            "-movflags",
            "+faststart",
            str(tmp_out),
        ]
        res = subprocess.run(cmd, capture_output=True, text=True)
        if res.returncode != 0:
            raise RuntimeError(f"ffmpeg transcode failed: {res.stderr.strip()}")
        if probe_audio(tmp_out) is None:
            raise RuntimeError(f"ffprobe validation failed for {tmp_out}")
        os.replace(tmp_out, out_path)
    finally:
        tmp_in.unlink(missing_ok=True)
        if tmp_out.exists():
            tmp_out.unlink(missing_ok=True)


def build_full_preview(audio_files: list[Path], preview_path: Path, pause_seconds: float = 0.8) -> dict:
    """Stitch all page .m4a files with a pause between pages into one preview .m4a."""
    preview_path.parent.mkdir(parents=True, exist_ok=True)
    cmd = ["ffmpeg", "-y", "-v", "error"]
    for p in audio_files:
        cmd += ["-i", str(p)]

    filter_parts = []
    concat_inputs = []
    n = len(audio_files)
    for idx in range(n):
        concat_inputs.append(f"[{idx}:a]")
        if idx < n - 1 and pause_seconds > 0:
            filter_parts.append(
                f"aevalsrc=0:s=24000:c=mono:d={pause_seconds}[sil{idx}]"
            )
            concat_inputs.append(f"[sil{idx}]")

    total_segments = len(concat_inputs)
    filter_parts.append(f"{''.join(concat_inputs)}concat=n={total_segments}:v=0:a=1[outa]")
    filter_complex = ";".join(filter_parts)

    cmd += [
        "-filter_complex",
        filter_complex,
        "-map",
        "[outa]",
        "-c:a",
        "aac",
        "-b:a",
        "64k",
        "-ar",
        "24000",
        "-ac",
        "1",
        "-movflags",
        "+faststart",
        str(preview_path),
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(f"ffmpeg preview stitch failed: {res.stderr.strip()}")
    info = probe_audio(preview_path)
    if info is None:
        raise RuntimeError(f"ffprobe failed on preview file {preview_path}")
    return info


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Generate Gemini TTS .m4a audio for Family ReadAlong stories."
    )
    parser.add_argument(
        "--folder",
        default=DEFAULT_FOLDER,
        help=f"Story folder under LevelTales/ReadAlongMedia/Family/ (default: {DEFAULT_FOLDER})",
    )
    parser.add_argument(
        "--voice",
        default=DEFAULT_VOICE,
        help=f"Gemini prebuilt voice name (default: {DEFAULT_VOICE})",
    )
    parser.add_argument(
        "--model",
        default=DEFAULT_MODEL,
        help=f"Gemini TTS model name (default: {DEFAULT_MODEL})",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Regenerate even if valid .m4a already exists",
    )
    parser.add_argument(
        "--delay",
        type=float,
        default=1.5,
        help="Seconds to sleep between API calls (default: 1.5)",
    )
    parser.add_argument(
        "--preview-output",
        type=Path,
        default=None,
        help="Optional path to output stitched full-book preview .m4a with 0.8s inter-page pauses",
    )
    parser.add_argument(
        "--limit",
        type=int,
        default=0,
        help="Optional max number of pages to process (0 = all pages)",
    )
    args = parser.parse_args()

    api_key = (
        os.environ.get("GEMINI_TTS_API_KEY")
        or os.environ.get("GEMINI_API_KEY")
        or ""
    ).strip()
    if not api_key:
        print(
            "Error: neither GEMINI_TTS_API_KEY nor GEMINI_API_KEY is set.",
            file=sys.stderr,
        )
        return 1

    story_dir = repo_root() / "LevelTales" / "ReadAlongMedia" / "Family" / args.folder
    pages_path = story_dir / "pages.json"
    if not pages_path.is_file():
        print(f"Error: pages.json not found at {pages_path}", file=sys.stderr)
        return 1

    pages: list[str] = json.loads(pages_path.read_text(encoding="utf-8"))
    if not isinstance(pages, list) or not pages:
        print(f"Error: pages.json must be a non-empty JSON list of strings", file=sys.stderr)
        return 1
    if args.limit > 0:
        pages = pages[: args.limit]

    audio_dir = story_dir / "audio"
    audio_dir.mkdir(parents=True, exist_ok=True)

    print(
        f"Generating Gemini TTS for {args.folder} ({len(pages)} pages) "
        f"using model={args.model}, voice={args.voice}",
        flush=True,
    )

    manifest_pages: list[dict] = []
    audio_files: list[Path] = []
    generated_count = 0

    for idx, text in enumerate(pages, start=1):
        filename = f"{idx:02d}.m4a"
        out_path = audio_dir / filename
        audio_files.append(out_path)

        existing = None if args.force else probe_audio(out_path)
        if existing is not None:
            print(
                f"[{idx:02d}/{len(pages):02d}] skip existing {filename} "
                f"({existing['duration']:.2f}s, {existing['size']} bytes)",
                flush=True,
            )
            info = existing
        else:
            if generated_count > 0 and args.delay > 0:
                time.sleep(args.delay)
            print(f"[{idx:02d}/{len(pages):02d}] generating {filename}...", flush=True)
            audio_bytes, mime_type = call_gemini_tts(
                api_key=api_key,
                model=args.model,
                voice=args.voice,
                text=text,
            )
            transcode_to_m4a(audio_bytes, mime_type, out_path)
            info = probe_audio(out_path)
            if info is None:
                raise RuntimeError(f"Generated {filename} failed ffprobe validation")
            vol_db = detect_mean_volume_db(out_path)
            vol_str = f"{vol_db:.1f} dB" if vol_db is not None else "n/a"
            print(
                f"  -> ok ({mime_type} -> {info['duration']:.2f}s, "
                f"{info['size']} bytes, mean_vol={vol_str})",
                flush=True,
            )
            generated_count += 1

        manifest_pages.append(
            {
                "page": idx,
                "file": filename,
                "durationSeconds": round(info["duration"], 2),
                "text": text,
            }
        )

    manifest = {
        "model": args.model,
        "voice": args.voice,
        "language": "zh-CN",
        "pages": manifest_pages,
    }
    manifest_path = audio_dir / "manifest.json"
    manifest_path.write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )

    total_dur = sum(p["durationSeconds"] for p in manifest_pages)
    total_bytes = sum(p.stat().st_size for p in audio_files)
    print(
        f"Done! {len(manifest_pages)} pages, total duration={total_dur:.2f}s, "
        f"total size={total_bytes} bytes ({total_bytes / 1024:.1f} KiB). "
        f"Manifest written to {manifest_path}",
        flush=True,
    )

    if args.preview_output is not None:
        preview_info = build_full_preview(audio_files, args.preview_output, pause_seconds=0.8)
        print(
            f"Full preview written to {args.preview_output} "
            f"({preview_info['duration']:.2f}s, {preview_info['size']} bytes)",
            flush=True,
        )

    return 0


if __name__ == "__main__":
    sys.exit(main())
