"""Render only the English Three Little Pigs after explicit confirmation."""
import argparse
import getpass
import os
from pathlib import Path
import subprocess
import sys

from . import race_narration as race
from .classic_tracks import catalogue

DIGEST = "fe79bbcfb58a8797579310fb283f3a61da8c2642111e28b07b31f9f1168db1f7"
ROOT = Path.home() / "Library/Application Support/LevelTales"


def story():
    book = next((b for b in catalogue() if b["versionID"] == race.PIGS_REVISION), None)
    if not book or book["language"] != "en-US" or len(book["pages"]) != 6:
        raise ValueError("找不到指定的六页英文版，请检查项目版本。")
    lines = [p["sentences"][0] for p in book["pages"] if len(p["sentences"]) == 1]
    if race.sha("\n".join(lines).encode()) != DIGEST:
        raise ValueError("绘本正文已变化，已停止。")
    return book


def connect(voice):
    try:
        import websocket
    except ImportError:
        subprocess.run([sys.executable, "-m", "pip", "install", "--disable-pip-version-check",
                        "--target", str(ROOT / "SpeechTools"), "websocket-client==1.8.0"], check=True)
        import importlib
        importlib.invalidate_caches()
        sys.path.insert(0, str(ROOT / "SpeechTools"))
        import websocket
    key = os.environ.get("DASHSCOPE_API_KEY", "").strip() or getpass.getpass("百炼 API Key（输入不显示）：").strip()
    if not key or not key.isascii() or any(c.isspace() for c in key):
        raise ValueError("密钥格式无效。")
    return race.live_fetch(key, voice, "en", race.rate_for(race.PIGS_REVISION))


def run(voice, dry=False):
    book = story()
    revision = book["versionID"]
    boy = voice == race.JIELIDOU
    folder = race.DEST.parent.parent / revision / ("book-alternate" if boy else "book-default")
    full = race.FULL.with_name("three-pigs-" + ("jielidou" if boy else "huhu") + ".m4a")
    print(f"The Three Little Pigs · {race.NAMES[voice]} · {voice} · 英文 · {race.rate_for(revision)}×")
    cache = ROOT / "ThreePigs"
    ids = [race.cache_id(i, page["sentences"][0], voice, revision, "en")
           for i, page in enumerate(book["pages"], 1)]
    if race.installed(folder, voice, revision, DIGEST, 6):
        print("6 页音频已校验，未请求百炼。")
        if not full.exists() and not dry:
            clips = []
            for key in ids:
                clip = cache / (key + ".pcm")
                if not clip.exists():
                    print("缺少整本合并缓存，分页音频仍可播放。")
                    return folder
                data = clip.read_bytes()
                if data[:32].hex() != race.sha(data[32:]):
                    raise ValueError("合并缓存校验失败，未请求百炼。")
                clips.append(race.normalized(data[32:]))
            full.parent.mkdir(parents=True, exist_ok=True)
            race.encode(b"".join(clips), full)
        return full
    if folder.exists():
        raise ValueError("已有分页文件未通过校验，请先备份并检查。")
    missing = [key for key in ids if not (cache / (key + ".pcm")).exists()]
    retry = any((cache / (key + ".pending")).exists() for key in missing)
    print(f"共 6 页，需要新合成 {len(missing)} 页。")
    if dry:
        return
    fetch = None
    if missing:
        if retry and input("上次结果未知，可能重复计费。已核对账单并同意重试时输入 RETRY：") != "RETRY":
            return
        if input("百炼合成可能产生费用。确认只生成上述英文音轨？输入 y 继续：").strip().lower() != "y":
            return
        fetch = connect(voice)
    calls = race.build(cache, folder, full, fetch, voice=voice, book=book, retry_uncertain=retry)
    print(f"完成，新增合成 {calls} 页。请重新运行 Xcode 工程。")
    return full


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("voice", choices=["boy", "girl"], nargs="?", default="boy")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    path = run(race.JIELIDOU if args.voice == "boy" else race.VOICE, args.dry_run)
    if path:
        print(path)
        if sys.platform == "darwin" and not args.dry_run:
            subprocess.run(["open", "-R", str(path)])


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        sys.exit(str(error))
    except (KeyboardInterrupt, EOFError):
        sys.exit("已取消。")
    except Exception:
        sys.exit("生成未完成。请检查 Python 依赖、北京地域密钥、网络和音频编码工具。成功页已缓存。")
