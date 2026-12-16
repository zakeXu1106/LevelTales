"""Check the entire offline preview pack, including AAC decoding. Requires ffmpeg."""
import hashlib
import json
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1] / "LevelTales" / "StoryVoices"


def check(clip):
    path = ROOT / f"{clip['number']}.m4a"
    if hashlib.sha256(path.read_bytes()).hexdigest() != clip["sha256"]:
        raise ValueError(f"{path} has a different digest")
    raw = subprocess.check_output([
        "ffmpeg", "-v", "error", "-xerror", "-i", str(path),
        "-ac", "1", "-ar", "24000", "-f", "s16le", "-",
    ])
    # A last AAC frame may include up to 1023 samples of padding.
    if abs(len(raw) / 48000 - clip["seconds"]) > 0.05:
        raise ValueError(f"{path} duration mismatch")
    starts = clip["starts"]
    if not starts or starts[0] != 0:
        raise ValueError(f"{path} missing first sentence")
    for start, end in zip(starts, starts[1:] + [clip["seconds"]]):
        samples = raw[round(24000 * start) * 2:round(24000 * end) * 2]
        if start >= end or not any(samples):
            raise ValueError(f"{path} invalid or silent sentence at {start}s")
    return path


if __name__ == "__main__":
    index = json.loads((ROOT / "index.json").read_text(encoding="utf-8"))
    with ThreadPoolExecutor(max_workers=4) as pool:
        files = set(pool.map(check, index.values()))
    if not files or len(files) != len(index) or files != set(ROOT.glob("*.m4a")):
        raise ValueError("Expected one file per distinct page in the index")
    print(f"{len(files)} AAC files passed checksum, decode, timing and silence checks.")

    roles = ROOT / "Roles"
    releases = json.loads((roles / "index.json").read_text())
    pages = [{**row, "number": f"Roles/{variant}/{page}", "starts": [0]}
             for variant, rows in releases.items() for page, row in enumerate(rows, 1)]
    with ThreadPoolExecutor(max_workers=4) as pool:
        audio = set(pool.map(check, pages))
    if not pages or audio != set(roles.rglob("*.m4a")) or len(audio) != len(pages):
        raise ValueError("Missing or orphaned voice track")
    print(f"{len(releases)} editions, {len(audio)} whole-page auditions passed.")
