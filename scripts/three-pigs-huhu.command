#!/bin/bash
# Self-contained Mac launcher. Keep stdin available for confirmation and getpass.
set -eu
# Bash 3.2 can misparse apostrophes inside a heredoc in command substitution.
# read stops at EOF (no NUL delimiter), leaving terminal stdin for Python.
IFS= read -r -d '' program <<'LEVELTALES_PY' || :
#!/usr/bin/env python3
"""The Three Little Pigs | python3 -I three-pigs.py [boy|girl] [--dry-run]"""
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

import uuid
import time

ROOT = Path.home() / "Library/Application Support/LevelTales"
OUTPUT = Path.home() / "Downloads/ThreeLittlePigs"
SYNTHESIS_URL = 'wss://dashscope.aliyuncs.com/api-ws/v1/inference'
HOST = 'dashscope.aliyuncs.com'
MAX_WAV_BYTES = 5825536
VOICE = 'longhuhu_v3'
JIELIDOU = 'longjielidou_v3'
NAMES = {'longhuhu_v3': '龙呼呼', 'longjielidou_v3': '龙杰力豆'}
MODEL = 'cosyvoice-v3-flash'
RATE = 1.0
HZ = 24000
PIGS_REVISION = '88d428f2-febf-547d-8789-122c45d7d4a1'
DIGEST = 'fe79bbcfb58a8797579310fb283f3a61da8c2642111e28b07b31f9f1168db1f7'
REVISION = PIGS_REVISION
TEXT_HASH = DIGEST
LINES = [
    'Three little pigs gathered straw, sticks and bricks.',
    'One made a house of straw and one made a house of sticks.',
    'The third little pig laid red bricks, one by one.',
    'The wolf blew down the first two houses, and both pigs raced to the brick house.',
    'He huffed and he puffed, but the brick house stood firm.',
    'Away went the wolf, and the three little pigs sat down to share some soup.',
]


def story():
    if sha("\n".join(LINES).encode()) != DIGEST:
        raise ValueError("绘本正文已变化，已停止。")
    return {"versionID": PIGS_REVISION, "language": "en-US",
            "pages": [{"sentences": [line]} for line in LINES]}


class ProviderError(Exception):
    """A code safe to return to a client. Never expose upstream response bodies."""

    def __init__(self, code: str, retryable: bool = False):
        super().__init__(code)
        self.code = code
        self.retryable = retryable


class _DashScopeTransport:
    def __init__(self, key, connect_ws):
        self._key = key
        self._connect_ws = connect_ws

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


def sha(data):
    return hashlib.sha256(data).hexdigest()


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
        raise ValueError("缺少绘本")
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
                    print(f"正在合成第 {i} 页…", flush=True)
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


def connect(voice):
    sys.path.insert(0, str(ROOT / "SpeechTools"))
    try:
        import websocket
    except ImportError:
        subprocess.run([sys.executable, "-I", "-m", "pip", "install", "--disable-pip-version-check",
                        "--target", str(ROOT / "SpeechTools"), "websocket-client==1.8.0"], check=True)
        import importlib
        importlib.invalidate_caches()
        sys.path.insert(0, str(ROOT / "SpeechTools"))
        import websocket
    key = os.environ.get("DASHSCOPE_API_KEY", "").strip() or getpass.getpass("百炼 API Key（输入不显示）：").strip()
    if not key or not key.isascii() or any(c.isspace() for c in key):
        raise ValueError("密钥格式无效。")
    return live_fetch(key, voice, "en", rate_for(PIGS_REVISION))


def run(voice, dry=False):
    book = story()
    revision = book["versionID"]
    boy = voice == JIELIDOU
    folder = OUTPUT / "Approved" / revision / ("book-alternate" if boy else "book-default")
    full = OUTPUT / ("three-pigs-" + ("jielidou" if boy else "huhu") + ".m4a")
    print(f"The Three Little Pigs · {NAMES[voice]} · {voice} · 英文 · {rate_for(revision)}×")
    cache = ROOT / "ThreePigs"
    ids = [cache_id(i, page["sentences"][0], voice, revision, "en")
           for i, page in enumerate(book["pages"], 1)]
    if installed(folder, voice, revision, DIGEST, 6):
        print("6 页音频已校验，未请求百炼。")
        if not full.exists() and not dry:
            clips = []
            for key in ids:
                clip = cache / (key + ".pcm")
                if not clip.exists():
                    print("缺少整本合并缓存，分页音频仍可播放。")
                    return folder
                data = clip.read_bytes()
                if data[:32].hex() != sha(data[32:]):
                    raise ValueError("合并缓存校验失败，未请求百炼。")
                clips.append(normalized(data[32:]))
            full.parent.mkdir(parents=True, exist_ok=True)
            encode(b"".join(clips), full)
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
    calls = build(cache, folder, full, fetch, voice=voice, book=book, retry_uncertain=retry)
    print(f"完成，新增合成 {calls} 页。")
    return full


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("voice", choices=["boy", "girl"], nargs="?", default="boy")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    path = run(JIELIDOU if args.voice == "boy" else VOICE, args.dry_run)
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
LEVELTALES_PY
exec python3 -I -c "$program" girl "$@"
