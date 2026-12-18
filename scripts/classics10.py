#!/usr/bin/env python3
"""Classic narrations | python3 -I classics10.py [--dry-run]"""
from __future__ import annotations

import argparse
import zipfile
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
OUTPUT = Path.home() / "Downloads/LevelTales10"
SYNTHESIS_URL = 'wss://dashscope.aliyuncs.com/api-ws/v1/inference'
HOST = 'dashscope.aliyuncs.com'
MAX_WAV_BYTES = 5825536
VOICE = 'longhuhu_v3'
JIELIDOU = 'longjielidou_v3'
NAMES = {'longhuhu_v3': '龙呼呼', 'longjielidou_v3': '龙杰力豆'}
MODEL = 'cosyvoice-v3-flash'
RATE = 1.0
HZ = 24000
BOOKS = [
  {
    "title": "The Tortoise and the Hare",
    "versionID": "919efede-0699-58c4-a1c8-404226aedb23",
    "language": "en-US",
    "pages": [
      {
        "sentences": [
          "One morning, Hare and Tortoise spotted an apple tree on the hill."
        ]
      },
      {
        "sentences": [
          "Let’s race to the tree, said Hare!"
        ]
      },
      {
        "sentences": [
          "Tortoise nodded and took one small step."
        ]
      },
      {
        "sentences": [
          "Hop, hop, hop!"
        ]
      },
      {
        "sentences": [
          "Hare looked back and saw Tortoise by the flowers."
        ]
      },
      {
        "sentences": [
          "In a patch of shade, Hare yawned."
        ]
      },
      {
        "sentences": [
          "A soft breeze rocked Hare to sleep."
        ]
      },
      {
        "sentences": [
          "Step by step, Tortoise tiptoed past Hare."
        ]
      },
      {
        "sentences": [
          "A leaf tickled the tip of a pink nose."
        ]
      },
      {
        "sentences": [
          "Hare woke up and raced up the hill."
        ]
      },
      {
        "sentences": [
          "There was Tortoise, waving under the apple tree!"
        ]
      },
      {
        "sentences": [
          "This time, the two friends walked home side by side."
        ]
      }
    ],
    "voices": [
      "longhuhu_v3",
      "longjielidou_v3"
    ]
  },
  {
    "title": "乌鸦喝水",
    "versionID": "edd55ccf-969e-5a15-93f1-a35277f34fb3",
    "language": "zh-CN",
    "pages": [
      {
        "sentences": [
          "太阳暖烘烘，小乌鸦口渴了。"
        ]
      },
      {
        "sentences": [
          "草丛里有一只蓝色的水壶。"
        ]
      },
      {
        "sentences": [
          "小乌鸦往里瞧，壶底有一点水。"
        ]
      },
      {
        "sentences": [
          "它伸长了脖子。"
        ]
      },
      {
        "sentences": [
          "哎呀，嘴巴还是够不着！"
        ]
      },
      {
        "sentences": [
          "壶边躺着几颗圆圆的小石子。"
        ]
      },
      {
        "sentences": [
          "小乌鸦衔起一颗，放进壶里。"
        ]
      },
      {
        "sentences": [
          "扑通，水面升高了一点。"
        ]
      },
      {
        "sentences": [
          "再放一颗，水面又升高了一点。"
        ]
      },
      {
        "sentences": [
          "扑通，扑通，小乌鸦看见了水里的自己。"
        ]
      },
      {
        "sentences": [
          "这回，嘴尖刚好碰到了水。"
        ]
      },
      {
        "sentences": [
          "咕嘟，咕嘟，小乌鸦喝了个痛快。"
        ]
      }
    ],
    "voices": [
      "longhuhu_v3",
      "longjielidou_v3"
    ]
  },
  {
    "title": "猴子捞月",
    "versionID": "343987a9-df19-5f14-8d98-58785ce590b0",
    "language": "zh-CN",
    "pages": [
      {
        "sentences": [
          "小猴往水里一看，咦，月亮掉进池塘啦！"
        ]
      },
      {
        "sentences": [
          "“快来呀，咱们把月亮捞上来！”"
        ]
      },
      {
        "sentences": [
          "猴子们一个拉着一个，从树枝上倒挂下来。"
        ]
      },
      {
        "sentences": [
          "小手刚碰到月亮，月亮就碎成了金闪闪的波纹。"
        ]
      },
      {
        "sentences": [
          "“瞧，月亮好好地挂在天上呢！”"
        ]
      },
      {
        "sentences": [
          "池水静了，月亮又回来了，小猴们笑成了一团。"
        ]
      }
    ],
    "voices": [
      "longhuhu_v3",
      "longjielidou_v3"
    ]
  },
  {
    "title": "三只小猪",
    "versionID": "30264c1b-c076-5d2f-8b05-bb5347270129",
    "language": "zh-CN",
    "pages": [
      {
        "sentences": [
          "三只小猪各自找来盖房子的材料。"
        ]
      },
      {
        "sentences": [
          "老大搭了草房，老二搭了木房。"
        ]
      },
      {
        "sentences": [
          "老三把红砖一块一块地砌好。"
        ]
      },
      {
        "sentences": [
          "大灰狼呼呼一吹，草房和木房都散了，两只小猪赶紧跑进砖房。"
        ]
      },
      {
        "sentences": [
          "大灰狼使劲吹呀吹，砖房纹丝不动。"
        ]
      },
      {
        "sentences": [
          "大灰狼只好走了，三只小猪围在桌边，喝着热乎乎的汤。"
        ]
      }
    ],
    "voices": [
      "longhuhu_v3",
      "longjielidou_v3"
    ]
  },
  {
    "title": "狐假虎威",
    "versionID": "870ebe41-dd46-531e-b53d-7cd59d70d9b7",
    "language": "zh-CN",
    "pages": [
      {
        "sentences": [
          "一只大老虎拦住了狐狸的去路。"
        ]
      },
      {
        "sentences": [
          "狐狸昂起头说：“老天爷派我来管百兽，你可不能吃我！”"
        ]
      },
      {
        "sentences": [
          "“不信就跟我来，看谁敢不躲开！”"
        ]
      },
      {
        "sentences": [
          "狐狸大摇大摆走在前面，老虎半信半疑地跟着。"
        ]
      },
      {
        "sentences": [
          "小兔和小鹿一看见老虎，撒腿就跑。"
        ]
      },
      {
        "sentences": [
          "老虎以为大家怕狐狸，哪里知道，大家怕的正是它自己！"
        ]
      }
    ],
    "voices": [
      "longhuhu_v3",
      "longjielidou_v3"
    ]
  },
  {
    "title": "画龙点睛",
    "versionID": "2da13cb9-2927-5dfd-bd66-3e7be844e083",
    "language": "zh-CN",
    "pages": [
      {
        "sentences": [
          "很久以前，画家张僧繇在墙上画了四条龙。"
        ]
      },
      {
        "sentences": [
          "龙鳞闪闪发亮，可龙眼里怎么没有瞳仁呢？"
        ]
      },
      {
        "sentences": [
          "画家说：“一点上眼睛，龙就会飞走呀！”"
        ]
      },
      {
        "sentences": [
          "大家不信，画家便提起笔，给两条龙点上了眼睛。"
        ]
      },
      {
        "sentences": [
          "轰隆一声雷响，两条龙从墙上腾空而起！"
        ]
      },
      {
        "sentences": [
          "它们飞进了云里，墙上只剩下两条没点眼睛的龙。"
        ]
      }
    ],
    "voices": [
      "longhuhu_v3",
      "longjielidou_v3"
    ]
  },
  {
    "title": "The Little Red Hen",
    "versionID": "7a58f4f2-d05a-5d34-b7d5-156480b83a26",
    "language": "en-US",
    "pages": [
      {
        "sentences": [
          "A little red hen found some grains of wheat."
        ]
      },
      {
        "sentences": [
          "No one would help, so she planted them herself."
        ]
      },
      {
        "sentences": [
          "When the wheat turned gold, she cut it all herself."
        ]
      },
      {
        "sentences": [
          "She took it to the mill and brought home a bag of flour."
        ]
      },
      {
        "sentences": [
          "When the warm bread came out of the oven, everyone wanted a slice!"
        ]
      },
      {
        "sentences": [
          "The little red hen shared the loaf with her chicks."
        ]
      }
    ],
    "voices": [
      "longhuhu_v3",
      "longjielidou_v3"
    ]
  },
  {
    "title": "The Lion and the Mouse",
    "versionID": "1520c903-899f-56af-b383-a32f21d33105",
    "language": "en-US",
    "pages": [
      {
        "sentences": [
          "A little mouse ran across a sleeping lion’s nose."
        ]
      },
      {
        "sentences": [
          "“Let me go, and one day I will help you!” squeaked the mouse."
        ]
      },
      {
        "sentences": [
          "The lion laughed, lifted his paw and let the mouse go."
        ]
      },
      {
        "sentences": [
          "One day the lion got caught in a net and roared for help."
        ]
      },
      {
        "sentences": [
          "The mouse heard him and nibbled through the ropes."
        ]
      },
      {
        "sentences": [
          "“Even a little friend can be a big help,” said the grateful lion."
        ]
      }
    ],
    "voices": [
      "longhuhu_v3",
      "longjielidou_v3"
    ]
  },
  {
    "title": "The Ugly Duckling",
    "versionID": "33657e49-5889-5704-be9f-af2de5ada6ee",
    "language": "en-US",
    "pages": [
      {
        "sentences": [
          "Out of the last egg came a big gray duckling."
        ]
      },
      {
        "sentences": [
          "The yellow ducklings left him out because he looked different."
        ]
      },
      {
        "sentences": [
          "In autumn he watched a flock of beautiful white swans fly by."
        ]
      },
      {
        "sentences": [
          "Through the long cold winter he sheltered among the reeds."
        ]
      },
      {
        "sentences": [
          "In spring he looked into the water and saw a white swan looking back!"
        ]
      },
      {
        "sentences": [
          "He had been a swan all along, and now he glided along with his new friends."
        ]
      }
    ],
    "voices": [
      "longhuhu_v3",
      "longjielidou_v3"
    ]
  },
  {
    "title": "The North Wind and the Sun",
    "versionID": "493e0b4b-5065-55e4-bfb9-47bffc0765b4",
    "language": "en-US",
    "pages": [
      {
        "sentences": [
          "The North Wind and the Sun argued about who was stronger."
        ]
      },
      {
        "sentences": [
          "Could either of them make a traveler take off his red cloak?"
        ]
      },
      {
        "sentences": [
          "The North Wind blew as hard as he could."
        ]
      },
      {
        "sentences": [
          "The harder he blew, the tighter the traveler held his cloak."
        ]
      },
      {
        "sentences": [
          "Then the Sun smiled and shone gently on the traveler."
        ]
      },
      {
        "sentences": [
          "Soon the traveler felt so warm that he took off his cloak."
        ]
      }
    ],
    "voices": [
      "longhuhu_v3",
      "longjielidou_v3"
    ]
  }
]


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
    return RATE


def cache_id(number, text, voice=VOICE, revision=None, language="zh"):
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


def installed(folder, voice=VOICE, revision=None, digest=None, count=12):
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


def credentials():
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
    return key


def run(dry=False):
    cache = ROOT / "Classics10"
    jobs, missing, uncertain = [], 0, False
    for book in BOOKS:
        rev = book["versionID"]
        lines = [page["sentences"][0] for page in book["pages"]]
        digest = sha("\n".join(lines).encode())
        for voice in book["voices"]:
            slot = "book-default" if voice == VOICE else "book-alternate"
            dest = OUTPUT / "LevelTales/ReadAlongMedia/Approved" / rev / slot
            full = OUTPUT / "试听" / (book["title"] + "-" + NAMES[voice] + ".m4a")
            jobs.append((book, voice, dest, full))
            if installed(dest, voice, rev, digest, len(lines)):
                continue
            if dest.exists():
                raise ValueError(f"{dest} 已存在但校验失败，请先备份检查。")
            for i, line in enumerate(lines, 1):
                key = cache_id(i, line, voice, rev, book["language"][:2])
                if not (cache / (key + ".pcm")).exists():
                    missing += 1
                    uncertain |= (cache / (key + ".pending")).exists()
            print(book["title"], NAMES[voice], len(lines), "页")
    print(f"共 {len(BOOKS)} 本，{len(jobs)} 条音轨，本次待合成 {missing} 页。")
    if dry:
        return
    key = None
    if missing:
        if uncertain and input("上次有请求结果未知，可能重复计费。核对账单后输入 RETRY 同意重试：") != "RETRY":
            return
        if input("百炼按用量计费。确认合成上述缺页？输入 y 继续：").strip().lower() != "y":
            return
        key = credentials()
    for index, (book, voice, dest, full) in enumerate(jobs, 1):
        print(f"[{index}/{len(jobs)}]", book["title"], NAMES[voice], flush=True)
        fetch = live_fetch(key, voice, book["language"][:2], rate_for(book["versionID"])) if key else None
        build(cache, dest, full, fetch, voice=voice, book=book, retry_uncertain=uncertain)
    # Send only the app's verified assets, never the cache, credentials or other local files.
    archive = OUTPUT / "LevelTales10.zip"
    with tempfile.TemporaryDirectory(dir=OUTPUT) as temp:
        ready = Path(temp) / archive.name
        with zipfile.ZipFile(ready, "w") as bundle:
            for book, _, dest, _ in jobs:
                for name in ["manifest.json"] + [f"{i+1}.m4a" for i in range(len(book["pages"]))]:
                    path = dest / name
                    bundle.write(path, path.relative_to(OUTPUT))
        ready.replace(archive)
    print("完成，请上传", archive)
    if sys.platform == "darwin":
        subprocess.run(["open", "-R", str(archive)])
    return archive


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true")
    try:
        run(parser.parse_args().dry_run)
    except (KeyboardInterrupt, EOFError):
        sys.exit("已取消。成功页保留。")
    except BlockingIOError:
        sys.exit("已有任务在运行，请勿重复启动。")
    except ConnectionRejected:
        sys.exit("连接百炼失败，请检查网络和北京地域密钥。成功页已保存。")
    except ProviderError:
        sys.exit("百炼未完成合成。请检查账户余额、模型权限和账单。成功页已保存。")
    except ValueError as error:
        sys.exit(str(error))
    except Exception:
        sys.exit("任务中断。请检查网络、Python 依赖和音频编码工具。重跑会复用已缓存页面。")
