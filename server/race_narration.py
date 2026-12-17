"""Produce the Chinese race book once, outside the iOS app. No live calls on import."""
from __future__ import annotations

import argparse
from array import array
import fcntl
import getpass
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import wave

from .provider_cosy import _DashScopeTransport
from .provider import ProviderError

ROOT = Path(__file__).resolve().parents[1]
REVISION = "8a42dc0e-23af-57af-ad78-8a7570b3fab2"
TEXT_HASH = "189823c6ad12ef04428b48eb32c5150496287686738320eafedf1bb10dc83f67"
VOICE = "longhuhu_v3"
JIELIDOU = "longjielidou_v3"
NAMES = {VOICE: "龙呼呼", JIELIDOU: "龙杰力豆"}
MODEL = "cosyvoice-v3-flash"
RATE = 1.0
HZ = 24000
DEST = ROOT / "LevelTales/ReadAlongMedia/Approved" / REVISION / "book-default"
FULL = ROOT / "docs/audio/tortoise-huhu.m4a"


def sha(data):
    return hashlib.sha256(data).hexdigest()


def pages():
    items = json.loads((ROOT / "LevelTales/ReadAlongMedia/Classics/stories.json").read_text(encoding="utf8"))
    book = next(b for b in items if b["versionID"] == REVISION and b["language"] == "zh-CN")
    text = ["".join(p["sentences"]) for p in book["pages"]]
    if len(text) != 12 or sha("\n".join(text).encode()) != TEXT_HASH:
        raise ValueError("《龟兔赛跑》正文已修改，停止生成。")
    return text


PIGS_REVISION = "88d428f2-febf-547d-8789-122c45d7d4a1"


def rate_for(revision):
    return 0.9 if revision == PIGS_REVISION else RATE


def cache_id(number, text, voice=VOICE, revision=REVISION, language="zh"):
    return sha(json.dumps(["bailian", MODEL, voice, rate_for(revision), language, "pcm", HZ, revision, number, text]).encode())


def save(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        tmp.write(data)
        tmp.flush()
        os.fsync(tmp.fileno())
    Path(tmp.name).replace(path)


def normalized(raw):
    if not raw or len(raw) % 2 or len(raw) > HZ * 2 * 30 or raw.startswith(b"RIFF"):
        raise ValueError("音频格式异常，已保留文件，请检查。")
    samples = array("h", raw)
    if sys.byteorder != "little":
        samples.byteswap()
    start, end = 0, len(samples)
    while start < end and abs(samples[start]) < 100:
        start += 1
    while end > start and abs(samples[end-1]) < 100:
        end -= 1
    if end - start < HZ // 4:
        raise ValueError("音频过短或静音，已停止。")
    samples = samples[max(0, start-1200):end+1200]
    gain = min(1.8, 24000 / max(map(abs, samples)))
    pcm = array("h", (round(value*gain) for value in samples))
    if sys.byteorder != "little":
        pcm.byteswap()
    return pcm.tobytes() + bytes(2 * 6000)


def encode(data, output):
    with tempfile.TemporaryDirectory(dir=output.parent) as folder:
        source = Path(folder)/"page.wav"
        target = Path(folder)/"page.m4a"
        with wave.open(str(source), "wb") as wav:
            wav.setparams((1, 2, HZ, 0, "NONE", "not compressed"))
            wav.writeframes(data)
        if sys.platform == "darwin":
            command = ["/usr/bin/afconvert", "-f", "m4af", "-d", "aac", "-b", "64000", str(source), str(target)]
        else:
            command = ["ffmpeg", "-v", "error", "-i", str(source), "-c:a", "aac", "-b:a", "64k", str(target)]
        subprocess.run(command, check=True, timeout=60)
        payload = target.read_bytes()
        if len(payload) < 512 or payload[4:8] != b"ftyp":
            raise ValueError("AAC 编码失败。")
        target.replace(output)
        return sha(payload)


def installed(folder, voice=VOICE, revision=REVISION, digest=TEXT_HASH, count=12):
    try:
        doc = json.loads((folder/"manifest.json").read_text())
        return (doc["versionId"] == revision and doc["voice"] == voice and doc["model"] == MODEL
                and doc["textSHA256"] == digest and doc["speed"] == rate_for(revision)
                and len(doc["pages"]) == count and all(
                    row["number"] == index and sha((folder/f"{index}.m4a").read_bytes()) == row["sha256"]
                    for index, row in enumerate(doc["pages"], 1)))
    except (KeyError, ValueError, OSError, TypeError):
        return False


class ConnectionRejected(Exception):
    """No task or page text was sent."""


def build(cache, destination, full, fetch, *, retry_uncertain=False, voice=VOICE, book=None):
    if voice not in NAMES:
        raise ValueError("未知音色")
    if book is None:
        text, revision, locale = pages(), REVISION, "zh-CN"
    else:
        revision, locale = book["versionID"], book["language"]
        text = [p["sentences"][0] for p in book["pages"] if len(p["sentences"]) == 1]
        if len(text) != len(book["pages"]) or not text:
            raise ValueError("按页音轨需要每页一句。")
    text_hash = sha("\n".join(text).encode())
    check = (voice, revision, text_hash, len(text))
    if installed(destination, *check):
        return 0
    if destination.exists():
        raise ValueError("已有音轨未通过校验，请先备份并检查，未发起新请求。")
    cache.mkdir(parents=True, exist_ok=True)
    with (cache/"render.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if installed(destination, *check):
            return 0
        clips = []
        calls = 0
        for i, sentence in enumerate(text, 1):
            key = cache_id(i, sentence, voice, revision, locale[:2])
            clip, pending = cache/(key+".pcm"), cache/(key+".pending")
            if not clip.exists():
                if pending.exists() and not retry_uncertain:
                    raise ValueError(f"第 {i} 页上次结果未知，未自动重复请求。请核对百炼账单后再重试。")
                pending.touch()
                try:
                    raw = fetch(sentence)
                except ConnectionRejected:
                    pending.unlink()
                    raise
                save(clip, bytes.fromhex(sha(raw)) + raw)
                pending.unlink()
                calls += 1
            stored = clip.read_bytes()
            if stored[:32] != bytes.fromhex(sha(stored[32:])):
                raise ValueError(f"第 {i} 页缓存损坏，停止以免重复扣费。")
            clips.append(normalized(stored[32:]))
        destination.parent.mkdir(parents=True, exist_ok=True)
        full.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=destination.parent) as folder:
            ready = Path(folder)/"complete"
            ready.mkdir()
            entries = []
            for i, data in enumerate(clips, 1):
                digest = encode(data, ready/f"{i}.m4a")
                entries.append({"number": i, "sha256": digest, "format": "aac", "starts": [0],
                                "seconds": len(data)/(HZ*2)})
            manifest = {"versionId": revision, "locale": locale, "provider": "cosyvoice",
                        "variant": "book-default", "displayName": NAMES[voice] + " · 童声", "textSHA256": text_hash,
                        "model": MODEL, "voice": voice, "speed": rate_for(revision), "pages": entries}
            manifest["releaseId"] = sha(json.dumps(manifest, sort_keys=True).encode())
            save(ready/"manifest.json", json.dumps(manifest, indent=2, ensure_ascii=False).encode())
            if not installed(ready, *check):
                raise ValueError("成品校验未通过。")
            encode(b"".join(clips), full)
            ready.rename(destination)
        return calls


def live_fetch(key, voice=VOICE, language="zh", rate=RATE):
    from websocket import create_connection

    def connect(url, **options):
        # Use the runtime's HTTPS proxy and trust store, including for the upgrade.
        options.pop("http_no_proxy", None)
        try:
            return create_connection(url, **options)
        except Exception:
            raise ConnectionRejected from None

    service = _DashScopeTransport(key, connect_ws=connect)
    return lambda text: service.synthesis(MODEL, voice, text, language, rate, raw_pcm=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--voice", choices=NAMES, default=VOICE)
    parser.add_argument("--confirm-paid-synthesis", action="store_true")
    args = parser.parse_args()
    voice = args.voice
    destination = DEST if voice == VOICE else DEST.with_name("book-alternate")
    full = FULL if voice == VOICE else FULL.with_name("tortoise-jielidou.m4a")
    if installed(destination, voice):
        print(f"12 页{NAMES[voice]}旁白已保存，未请求百炼。")
        return
    cache = (Path.home()/"Library/Application Support/LevelTales/RaceAudio" if sys.platform == "darwin"
             else ROOT/".leveltales-local/race-audio")
    missing = [cache_id(i, text, voice) for i, text in enumerate(pages(), 1)
               if not (cache/(cache_id(i, text, voice)+".pcm")).exists()]
    retry = False
    fetch = None
    if missing:
        if any((cache/(key+".pending")).exists() for key in missing):
            print("上次有未确认的请求，重试可能重复计费。")
            retry = sys.stdin.isatty() and input("已核对百炼账单并同意重试？输入 RETRY 继续：") == "RETRY"
            if not retry:
                raise ValueError("已停止，保留所有成功页面。")
        print(f"仅生成中文《龟兔赛跑》{NAMES[voice]}版，需请求 {len(missing)} 页，百炼按实际用量计费。")
        if not args.confirm_paid_synthesis:
            if not sys.stdin.isatty() or input("同意生成请输入 y：").lower() != "y":
                raise ValueError("已取消。")
        key = os.environ.get("DASHSCOPE_API_KEY", "").strip()
        if not key and sys.stdin.isatty():
            key = getpass.getpass("粘贴百炼 API Key（输入不显示），按回车：").strip()
        if not key or not key.isascii() or any(c.isspace() for c in key):
            raise ValueError("未读取到有效的密钥。")
        fetch = live_fetch(key, voice)
    count = build(cache, destination, full, fetch, retry_uncertain=retry, voice=voice)
    print(f"已保存 12 页，新增请求 {count} 页。整本试听文件在 {full}。")


if __name__ == "__main__":
    try:
        main()
    except ConnectionRejected:
        sys.exit("百炼连接未建立，请检查网络、北京地域服务及密钥权限。未提交本页正文。")
    except (ValueError, BlockingIOError) as exc:
        sys.exit(str(exc))
    except (ProviderError, OSError, subprocess.SubprocessError, ImportError):
        sys.exit("未完成，请检查网络、百炼权限、密钥及编码工具。已保存的页面不会重新请求。")
    except Exception:
        sys.exit("百炼连接或处理异常。已停止，未自动重试。")
