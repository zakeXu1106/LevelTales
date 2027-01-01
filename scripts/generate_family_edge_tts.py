#!/usr/bin/env python3
"""Generate consistent child-voice Chinese read-along .m4a narration via edge-tts.

Synthesizes each page from LevelTales/ReadAlongMedia/Family/<Folder>/pages.json
using Microsoft Edge neural TTS (default: zh-CN-YunxiaNeural), applies two-pass
EBU R128 loudness normalization (I=-18 LUFS, LRA=7, TP=-1.5 dBFS) with ffmpeg,
transcodes to iOS-friendly 24kHz mono 64kbps AAC .m4a (+faststart), verifies
every page with ffprobe + ffmpeg loudnorm, and writes audio/manifest.json.
"""

from __future__ import annotations

import argparse
import asyncio
import json
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import edge_tts

DEFAULT_FOLDER = "Trip"
DEFAULT_VOICE = "zh-CN-YunxiaNeural"
DEFAULT_RATE = "-4%"
DEFAULT_PITCH = "+0Hz"
DEFAULT_TARGET_LUFS = -18.0
DEFAULT_LRA = 7.0
DEFAULT_TRUE_PEAK = -1.5
RETRY_DELAYS = [2, 5, 10, 20]
DEFAULT_CONCURRENCY = 4

CAST_BOOKS: dict[str, tuple[str, int]] = {
    "Train": ("brush", 1),
    "School": ("school", 0),
    "Sleep": ("sleep", 2),
    "Shot": ("shot", 1),
    "Trip": ("trip", 0),
    "Share": ("share", 0),
    "Rest": ("pacifier", 2),
    "Baby": ("baby", 1),
}
HERO_NAMES: dict[int, str] = {0: "芽芽", 1: "桃桃", 2: "月宝"}
HERO_ENDEARMENTS: dict[str, str] = {
    "芽芽": "小、嫩、芽",
    "桃桃": "小、桃、花",
    "月宝": "小、月、亮",
}


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def family_root() -> Path:
    return repo_root() / "LevelTales" / "ReadAlongMedia" / "Family"


def render_cast_line(
    template: str,
    portrait: int,
    name: str,
    aliases: tuple[str, ...] = (),
) -> str:
    """Mirror CottageSample.render(_:portrait:name:aliases:) in ReadAlongCatalog.swift."""
    other = "芽芽" if portrait == 1 else "桃桃"
    friend = "小伙伴" if (name == other or other in aliases) else other
    endearment = HERO_ENDEARMENTS.get(name, "小、宝、贝")
    return (
        template.replace("小、嫩、芽", endearment)
        .replace("{friend}", friend)
        .replace("{child}", name)
    )


def load_playful_scripts() -> dict[str, list[str]]:
    path = family_root() / "playful.json"
    if not path.is_file():
        raise FileNotFoundError(f"Missing playful.json: {path}")
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"Invalid playful.json: {path}")
    return data


def discover_family_folders() -> list[str]:
    base = family_root()
    folders: list[str] = []
    for entry in sorted(base.iterdir()):
        if entry.is_dir() and (entry / "pages.json").is_file():
            folders.append(entry.name)
    return folders


def preprocess_argv(argv: list[str]) -> list[str]:
    """Allow option values starting with '-' or '+' like `--rate -4%`."""
    value_flags = {"--rate", "--pitch", "--target-lufs", "--true-peak"}
    out: list[str] = []
    i = 0
    while i < len(argv):
        tok = argv[i]
        if tok in value_flags and i + 1 < len(argv):
            out.append(f"{tok}={argv[i + 1]}")
            i += 2
        else:
            out.append(tok)
            i += 1
    return out


def probe_audio(path: Path) -> dict | None:
    """Return audio metadata via ffprobe, or None if unreadable/invalid."""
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


def measure_loudnorm(
    path: Path,
    target_lufs: float = DEFAULT_TARGET_LUFS,
    lra: float = DEFAULT_LRA,
    true_peak: float = DEFAULT_TRUE_PEAK,
) -> dict:
    """Run ffmpeg loudnorm pass 1 and parse the JSON measurement summary."""
    af = f"loudnorm=I={target_lufs}:LRA={lra}:TP={true_peak}:print_format=json"
    cmd = [
        "ffmpeg",
        "-hide_banner",
        "-nostats",
        "-i",
        str(path),
        "-af",
        af,
        "-f",
        "null",
        "-",
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(f"ffmpeg loudnorm measure failed for {path}: {res.stderr.strip()}")
    matches = re.findall(r"\{[^{}]*\"input_i\"[^{}]*\}", res.stderr, flags=re.DOTALL)
    if not matches:
        raise RuntimeError(f"Could not parse loudnorm JSON for {path}:\n{res.stderr}")
    data = json.loads(matches[-1])
    return data


def normalize_and_transcode(
    src_path: Path,
    dst_path: Path,
    target_lufs: float = DEFAULT_TARGET_LUFS,
    lra: float = DEFAULT_LRA,
    true_peak: float = DEFAULT_TRUE_PEAK,
) -> None:
    """Two-pass EBU R128 loudness normalization to 24kHz mono 64kbps AAC .m4a."""
    stats = measure_loudnorm(src_path, target_lufs=target_lufs, lra=lra, true_peak=true_peak)
    af = (
        f"loudnorm=I={target_lufs}:LRA={lra}:TP={true_peak}"
        f":measured_I={stats['input_i']}"
        f":measured_TP={stats['input_tp']}"
        f":measured_LRA={stats['input_lra']}"
        f":measured_thresh={stats['input_thresh']}"
        f":offset={stats['target_offset']}"
        f":linear=true:print_format=summary"
    )
    tmp_out = dst_path.with_suffix(".tmp.m4a")
    cmd = [
        "ffmpeg",
        "-y",
        "-hide_banner",
        "-loglevel",
        "error",
        "-i",
        str(src_path),
        "-af",
        af,
        "-ar",
        "24000",
        "-ac",
        "1",
        "-c:a",
        "aac",
        "-b:a",
        "64k",
        "-movflags",
        "+faststart",
        str(tmp_out),
    ]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        tmp_out.unlink(missing_ok=True)
        raise RuntimeError(f"ffmpeg transcode failed for {dst_path}: {res.stderr.strip()}")
    tmp_out.replace(dst_path)


async def synthesize_edge_tts_once(
    text: str,
    voice: str,
    rate: str,
    pitch: str,
    out_mp3: Path,
) -> None:
    communicate = edge_tts.Communicate(text=text, voice=voice, rate=rate, pitch=pitch)
    await communicate.save(str(out_mp3))


def synthesize_with_retry(
    text: str,
    voice: str,
    rate: str,
    pitch: str,
    out_mp3: Path,
) -> None:
    last_err: Exception | None = None
    attempts = len(RETRY_DELAYS) + 1
    for attempt in range(attempts):
        try:
            asyncio.run(synthesize_edge_tts_once(text, voice, rate, pitch, out_mp3))
            if out_mp3.is_file() and out_mp3.stat().st_size >= 512:
                return
            raise RuntimeError("edge-tts produced empty or truncated output")
        except Exception as exc:  # noqa: BLE001
            last_err = exc
            if attempt < len(RETRY_DELAYS):
                delay = RETRY_DELAYS[attempt]
                print(
                    f"  [retry {attempt + 1}/{len(RETRY_DELAYS)}] edge-tts error: {exc}; sleeping {delay}s",
                    file=sys.stderr,
                )
                time.sleep(delay)
    raise RuntimeError(f"edge-tts failed after {attempts} attempts: {last_err}") from last_err


def verify_output_file(
    path: Path,
    target_lufs: float = DEFAULT_TARGET_LUFS,
    lra: float = DEFAULT_LRA,
    true_peak: float = DEFAULT_TRUE_PEAK,
) -> dict:
    """Probe and measure final .m4a file; raise if any quality gate fails."""
    meta = probe_audio(path)
    if meta is None:
        raise RuntimeError(f"ffprobe validation failed for {path}")
    if meta["codec"] != "aac" or meta["sample_rate"] != 24000 or meta["channels"] != 1:
        raise RuntimeError(
            f"Unexpected stream format for {path}: codec={meta['codec']} "
            f"sr={meta['sample_rate']} ch={meta['channels']}"
        )
    stats = measure_loudnorm(path, target_lufs=target_lufs, lra=lra, true_peak=true_peak)
    integrated_lufs = float(stats["input_i"])
    true_peak_dbfs = float(stats["input_tp"])
    if integrated_lufs <= -45.0:
        raise RuntimeError(f"{path.name} appears silent: integrated={integrated_lufs:.2f} LUFS")
    if true_peak_dbfs > -1.0:
        raise RuntimeError(f"{path.name} true peak exceeds -1.0 dBFS: {true_peak_dbfs:.2f} dBFS")
    if abs(integrated_lufs - target_lufs) > 1.0:
        raise RuntimeError(
            f"{path.name} loudness out of tolerance ({target_lufs} ± 1.0 LUFS): "
            f"{integrated_lufs:.2f} LUFS"
        )
    return {
        "duration": meta["duration"],
        "size": meta["size"],
        "integrated_lufs": integrated_lufs,
        "true_peak_dbfs": true_peak_dbfs,
    }


def process_folder(
    folder: str,
    voice: str,
    rate: str,
    pitch: str,
    target_lufs: float,
    lra: float,
    true_peak: float,
    force: bool,
) -> dict:
    story_dir = family_root() / folder
    pages_path = story_dir / "pages.json"
    if not pages_path.is_file():
        raise FileNotFoundError(f"Missing pages.json: {pages_path}")

    pages: list[str] = json.loads(pages_path.read_text(encoding="utf-8"))
    if not isinstance(pages, list) or not pages:
        raise ValueError(f"Invalid or empty pages.json: {pages_path}")

    audio_dir = story_dir / "audio"
    audio_dir.mkdir(parents=True, exist_ok=True)

    print(
        f"=== Generating Family/{folder} ({len(pages)} pages) | "
        f"voice={voice} rate={rate} pitch={pitch} target={target_lufs} LUFS ==="
    )

    manifest_pages: list[dict] = []
    with tempfile.TemporaryDirectory(prefix=f"edge_tts_{folder}_") as tmp_dir_str:
        tmp_dir = Path(tmp_dir_str)
        for idx, text in enumerate(pages, start=1):
            filename = f"{idx:02d}.m4a"
            out_m4a = audio_dir / filename
            raw_mp3 = tmp_dir / f"{idx:02d}.mp3"

            need_generate = force or probe_audio(out_m4a) is None
            if need_generate:
                synthesize_with_retry(text=text, voice=voice, rate=rate, pitch=pitch, out_mp3=raw_mp3)
                normalize_and_transcode(
                    src_path=raw_mp3,
                    dst_path=out_m4a,
                    target_lufs=target_lufs,
                    lra=lra,
                    true_peak=true_peak,
                )
                action = "generated"
            else:
                action = "reused"

            metrics = verify_output_file(
                out_m4a,
                target_lufs=target_lufs,
                lra=lra,
                true_peak=true_peak,
            )
            print(
                f"  [{idx:02d}/{len(pages):02d}] {filename} ({action}) "
                f"dur={metrics['duration']:.2f}s "
                f"LUFS={metrics['integrated_lufs']:.2f} "
                f"TP={metrics['true_peak_dbfs']:.2f}dBFS "
                f"size={metrics['size']}B"
            )
            manifest_pages.append(
                {
                    "page": idx,
                    "file": filename,
                    "durationSeconds": round(metrics["duration"], 2),
                    "integratedLufs": round(metrics["integrated_lufs"], 2),
                    "truePeakDbfs": round(metrics["true_peak_dbfs"], 2),
                    "text": text,
                }
            )

    manifest = {
        "engine": "edge-tts",
        "voice": voice,
        "language": "zh-CN",
        "rate": rate,
        "pitch": pitch,
        "targetLufs": target_lufs,
        "pages": manifest_pages,
    }
    manifest_path = audio_dir / "manifest.json"
    manifest_path.write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    print(f"Wrote {manifest_path} ({len(manifest_pages)} pages)")
    return manifest


async def synthesize_with_retry_async(
    text: str,
    voice: str,
    rate: str,
    pitch: str,
    out_mp3: Path,
    sem: asyncio.Semaphore,
    label: str = "",
) -> None:
    last_err: Exception | None = None
    attempts = len(RETRY_DELAYS) + 1
    for attempt in range(attempts):
        try:
            async with sem:
                await synthesize_edge_tts_once(text, voice, rate, pitch, out_mp3)
            if out_mp3.is_file() and out_mp3.stat().st_size >= 512:
                return
            raise RuntimeError("edge-tts produced empty or truncated output")
        except Exception as exc:  # noqa: BLE001
            last_err = exc
            out_mp3.unlink(missing_ok=True)
            if attempt < len(RETRY_DELAYS):
                delay = RETRY_DELAYS[attempt]
                prefix = f"[{label}] " if label else ""
                print(
                    f"  {prefix}[retry {attempt + 1}/{len(RETRY_DELAYS)}] "
                    f"edge-tts error: {exc}; sleeping {delay}s",
                    file=sys.stderr,
                )
                await asyncio.sleep(delay)
    raise RuntimeError(f"edge-tts failed after {attempts} attempts: {last_err}") from last_err


def cleanup_stale_cast_variants(audio_dir: Path, expected_rel_files: set[str]) -> list[str]:
    """Remove unused .m4a/.tmp.m4a files and empty directories under audio/cast*/."""
    removed: list[str] = []
    for cast_dir in sorted(audio_dir.glob("cast*")):
        if not cast_dir.is_dir():
            continue
        for entry in sorted(cast_dir.iterdir()):
            if not entry.is_file():
                continue
            rel = f"{cast_dir.name}/{entry.name}"
            if entry.name.endswith(".m4a") and rel not in expected_rel_files:
                entry.unlink()
                removed.append(rel)
        try:
            if not any(cast_dir.iterdir()):
                cast_dir.rmdir()
        except OSError:
            pass
    return removed


def process_cast_variants(
    folder: str,
    voice: str,
    rate: str,
    pitch: str,
    target_lufs: float,
    lra: float,
    true_peak: float,
    force: bool,
    concurrency: int = DEFAULT_CONCURRENCY,
    playful_scripts: dict[str, list[str]] | None = None,
) -> dict:
    """Generate non-default cast variant tracks and update manifest.json['variants'].

    Existing default 01..NN.m4a tracks and manifest['pages'] are preserved verbatim.
    """
    if folder not in CAST_BOOKS:
        raise ValueError(f"Unknown family folder for cast variants: {folder}")
    book_id, default_portrait = CAST_BOOKS[folder]

    story_dir = family_root() / folder
    pages_path = story_dir / "pages.json"
    audio_dir = story_dir / "audio"
    manifest_path = audio_dir / "manifest.json"

    if not pages_path.is_file():
        raise FileNotFoundError(f"Missing pages.json: {pages_path}")
    if not manifest_path.is_file():
        raise FileNotFoundError(f"Missing base manifest.json (run without --cast-variants first): {manifest_path}")

    default_pages: list[str] = json.loads(pages_path.read_text(encoding="utf-8"))
    manifest: dict = json.loads(manifest_path.read_text(encoding="utf-8"))
    scripts = playful_scripts if playful_scripts is not None else load_playful_scripts()
    if book_id not in scripts:
        raise KeyError(f"Missing book id '{book_id}' in playful.json")
    templates = scripts[book_id]

    if len(templates) != len(default_pages):
        raise ValueError(
            f"{folder} ({book_id}): playful.json count ({len(templates)}) != pages.json count ({len(default_pages)})"
        )
    manifest_pages = manifest.get("pages") or []
    if len(manifest_pages) != len(default_pages):
        raise ValueError(
            f"{folder}: manifest.json pages count ({len(manifest_pages)}) != pages.json count ({len(default_pages)})"
        )

    # Verify default portrait rendering matches pages.json and manifest.json["pages"] verbatim.
    default_name = HERO_NAMES[default_portrait]
    for idx, (template, default_text, m_page) in enumerate(zip(templates, default_pages, manifest_pages)):
        if m_page.get("text") != default_text:
            raise ValueError(f"{folder} page {idx + 1}: manifest text differs from pages.json")
        rendered_default = render_cast_line(
            template, portrait=default_portrait, name=default_name, aliases=(default_name, "")
        )
        if rendered_default != default_text:
            raise ValueError(
                f"{folder} page {idx + 1}: default cast{default_portrait} render differs from pages.json"
            )

    existing_variants_by_file: dict[str, dict] = {
        v["file"]: v
        for v in (manifest.get("variants") or [])
        if isinstance(v, dict) and isinstance(v.get("file"), str)
    }

    specs: list[tuple[int, int, str, str]] = []
    for portrait in (0, 1, 2):
        if portrait == default_portrait:
            continue
        name = HERO_NAMES[portrait]
        for idx, template in enumerate(templates):
            rendered = render_cast_line(template, portrait=portrait, name=name, aliases=(name, ""))
            if rendered != default_pages[idx]:
                rel_file = f"cast{portrait}/{idx + 1:02d}.m4a"
                specs.append((portrait, idx + 1, rel_file, rendered))

    print(
        f"=== Cast variants Family/{folder} (id={book_id}, default=cast{default_portrait}, "
        f"variants={len(specs)}) | voice={voice} rate={rate} pitch={pitch} "
        f"target={target_lufs} LUFS concurrency={concurrency} ==="
    )

    async def run_all(tmp_dir: Path) -> list[dict]:
        sem = asyncio.Semaphore(max(1, concurrency))

        async def handle_one(portrait: int, page_num: int, rel_file: str, rendered: str) -> dict:
            out_m4a = audio_dir / rel_file
            out_m4a.parent.mkdir(parents=True, exist_ok=True)
            raw_mp3 = tmp_dir / f"cast{portrait}_{page_num:02d}.mp3"

            reused = False
            metrics: dict | None = None
            existing = existing_variants_by_file.get(rel_file)
            if not force and existing and existing.get("text") == rendered and out_m4a.is_file():
                try:
                    metrics = await asyncio.to_thread(
                        verify_output_file,
                        out_m4a,
                        target_lufs,
                        lra,
                        true_peak,
                    )
                    reused = True
                except Exception:  # noqa: BLE001
                    metrics = None

            if not reused:
                await synthesize_with_retry_async(
                    text=rendered,
                    voice=voice,
                    rate=rate,
                    pitch=pitch,
                    out_mp3=raw_mp3,
                    sem=sem,
                    label=f"{folder}/{rel_file}",
                )
                await asyncio.to_thread(
                    normalize_and_transcode,
                    raw_mp3,
                    out_m4a,
                    target_lufs,
                    lra,
                    true_peak,
                )
                metrics = await asyncio.to_thread(
                    verify_output_file,
                    out_m4a,
                    target_lufs,
                    lra,
                    true_peak,
                )
                action = "generated"
            else:
                action = "reused"

            assert metrics is not None
            print(
                f"  [{folder}] {rel_file} ({action}) "
                f"dur={metrics['duration']:.2f}s "
                f"LUFS={metrics['integrated_lufs']:.2f} "
                f"TP={metrics['true_peak_dbfs']:.2f}dBFS "
                f"size={metrics['size']}B",
                flush=True,
            )
            return {
                "page": page_num,
                "portrait": portrait,
                "file": rel_file,
                "text": rendered,
                "durationSeconds": round(metrics["duration"], 2),
                "sizeBytes": metrics["size"],
                "codec": "aac",
                "sampleRate": 24000,
                "channels": 1,
                "integratedLufs": round(metrics["integrated_lufs"], 2),
                "truePeakDbfs": round(metrics["true_peak_dbfs"], 2),
            }

        tasks = [handle_one(p, pg, rf, txt) for (p, pg, rf, txt) in specs]
        results = await asyncio.gather(*tasks)
        results.sort(key=lambda item: (item["portrait"], item["page"]))
        return results

    with tempfile.TemporaryDirectory(prefix=f"edge_tts_cast_{folder}_") as tmp_dir_str:
        manifest_variants = asyncio.run(run_all(Path(tmp_dir_str)))

    expected_rel = {item["file"] for item in manifest_variants}
    removed = cleanup_stale_cast_variants(audio_dir, expected_rel)
    if removed:
        print(f"  Cleaned {len(removed)} stale variant file(s): {', '.join(removed)}")

    manifest["variants"] = manifest_variants
    manifest_path.write_text(
        json.dumps(manifest, indent=2, ensure_ascii=False) + "\n",
        encoding="utf-8",
    )
    print(f"Updated {manifest_path} ({len(manifest_pages)} default pages, {len(manifest_variants)} variants)")
    return manifest


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Generate child-voice Chinese read-along .m4a audio via edge-tts + two-pass loudnorm."
    )
    parser.add_argument(
        "--folder",
        default=DEFAULT_FOLDER,
        help=f"Story folder under LevelTales/ReadAlongMedia/Family/ (default: {DEFAULT_FOLDER})",
    )
    parser.add_argument(
        "--all",
        action="store_true",
        help="Generate audio for all story folders under LevelTales/ReadAlongMedia/Family/.",
    )
    parser.add_argument(
        "--cast-variants",
        action="store_true",
        help="Generate non-default hero variant tracks under audio/cast{p}/ and write manifest.json['variants'] without overwriting default 01..NN.m4a.",
    )
    parser.add_argument(
        "--concurrency",
        type=int,
        default=DEFAULT_CONCURRENCY,
        help=f"Max concurrent edge-tts synthesis requests in --cast-variants mode (default: {DEFAULT_CONCURRENCY}).",
    )
    parser.add_argument(
        "--voice",
        default=DEFAULT_VOICE,
        help=f"edge-tts voice name (default: {DEFAULT_VOICE}; e.g. zh-CN-XiaoyiNeural)",
    )
    parser.add_argument(
        "--rate",
        default=DEFAULT_RATE,
        help=f"edge-tts speaking rate adjustment (default: {DEFAULT_RATE})",
    )
    parser.add_argument(
        "--pitch",
        default=DEFAULT_PITCH,
        help=f"edge-tts pitch adjustment (default: {DEFAULT_PITCH})",
    )
    parser.add_argument(
        "--target-lufs",
        type=float,
        default=DEFAULT_TARGET_LUFS,
        help=f"Target EBU R128 integrated loudness in LUFS (default: {DEFAULT_TARGET_LUFS})",
    )
    parser.add_argument(
        "--lra",
        type=float,
        default=DEFAULT_LRA,
        help=f"Target EBU R128 loudness range (default: {DEFAULT_LRA})",
    )
    parser.add_argument(
        "--true-peak",
        type=float,
        default=DEFAULT_TRUE_PEAK,
        help=f"Target EBU R128 true peak ceiling in dBFS (default: {DEFAULT_TRUE_PEAK})",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Regenerate and overwrite existing target .m4a files.",
    )
    return parser.parse_args(preprocess_argv(argv))


def main(argv: list[str] | None = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    folders = discover_family_folders() if args.all else [args.folder]
    if args.cast_variants:
        playful_scripts = load_playful_scripts()
        for folder in folders:
            process_cast_variants(
                folder=folder,
                voice=args.voice,
                rate=args.rate,
                pitch=args.pitch,
                target_lufs=args.target_lufs,
                lra=args.lra,
                true_peak=args.true_peak,
                force=args.force,
                concurrency=args.concurrency,
                playful_scripts=playful_scripts,
            )
        return 0

    for folder in folders:
        process_folder(
            folder=folder,
            voice=args.voice,
            rate=args.rate,
            pitch=args.pitch,
            target_lufs=args.target_lufs,
            lra=args.lra,
            true_peak=args.true_peak,
            force=args.force,
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
