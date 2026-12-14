"""Configure paid story generation explicitly; fixture mode is the default."""
import hashlib
import http.client
import json
import os
import struct
import zlib
from urllib.parse import urlsplit

from .core import APIError

HOST = "dashscope.aliyuncs.com"
MAX_IMAGE = 2 * 1024 * 1024
STYLE = "Original paper-cut picture book for young children, rounded shapes, warm muted palette, no words."


class MockStoryProvider:
    def outline(self, brief):
        return self.write(brief)["pages"]

    def write(self, brief):
        english = brief["language"] == "en"
        pages = ([
            "A small rabbit finds a leaf.", "The leaf rests on a stone.", "The rabbit takes a slow step.",
            "A bird lands by the path.", "A soft wind moves the leaf.", "The rabbit watches the bird.",
            "The path turns toward home.", "A warm light fills the room.", "The rabbit sets the leaf down.",
            "A friend brings a cup.", "The two friends sit together.", "The rabbit whispers good night.",
        ] if english else [
            "小兔找到一片叶子。", "叶子停在石头上。", "小兔慢慢迈出一步。",
            "一只鸟落在路边。", "轻轻的风吹动叶子。", "小兔抬头看看小鸟。",
            "小路弯向家的方向。", "暖暖的灯光照亮屋子。", "小兔把叶子放下来。",
            "朋友拿来一只杯子。", "两个朋友坐在一起。", "小兔轻轻说晚安。",
        ])
        title = "A Quiet Walk" if english else "慢慢走回家"
        if brief.get("outline"):
            ending = "." if english else "。"
            pages = [line if line[-1] in ".!?。！？" else line + ending for line in brief["outline"]]
        return {"title": title, "anchor": "Small beige rabbit, long ears, round green scarf.",
                "pages": pages[:brief["pageCount"]]}

    def draw(self, anchor, text):
        # Deterministic, valid PNG, with a stable character shape and changing scenery.
        seed = hashlib.sha256(text.encode()).digest()
        color = hashlib.sha256(anchor.encode()).digest()
        rows = []
        for y in range(96):
            row = bytearray(b"\0")
            for x in range(160):
                rabbit = (x - 80)**2 + (y - 59)**2 < 19**2 or (
                    (abs(x - 72) < 4 or abs(x - 87) < 4) and 21 < y < 54
                )
                if rabbit:
                    rgb = (180 + color[0] % 50, 145 + color[1] % 38, 105 + color[2] % 39)
                elif y > 67 + (x + seed[0]) % 29 // 4:
                    rgb = (100 + seed[0] % 55, 145 + seed[1] % 34, 130 + seed[2] % 45)
                else:
                    rgb = (213 + seed[0] % 33, 208 + seed[1] % 36, 192 + seed[2] % 48)
                row.extend(rgb)
            rows.append(row)

        def chunk(kind, data):
            return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

        return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 160, 96, 8, 2, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(b"".join(rows))) + chunk(b"IEND", b""))


class DashScopeStoryProvider:
    def __init__(self, key):
        if not key or any(character.isspace() for character in key):
            raise APIError(503, "story_provider_unconfigured")
        self.key = key

    def _request(self, host, path, *, body=None, limit=MAX_IMAGE):
        conn = http.client.HTTPSConnection(host, timeout=45)
        try:
            if body is not None:
                conn.request("POST", path, json.dumps(body).encode(), {
                    "Authorization": "Bearer " + self.key, "Content-Type": "application/json",
                })
            else:
                conn.request("GET", path)
            response = conn.getresponse()
            result = response.read(limit + 1)
            if response.status != 200 or len(result) > limit:
                raise APIError(502, "story_provider_response", retryable=True)
            return result
        except (OSError, http.client.HTTPException):
            raise APIError(503, "story_provider_unavailable", retryable=True) from None
        finally:
            conn.close()

    def outline(self, brief):
        result = self._write_json(brief, "Create an outline for an original gentle picture book for the requested ageBand in months (72+ means six and up). "
                                  "Return JSON with pages, exactly one brief plot sentence per requested page. "
                                  "Use the requested language and exact page count.")
        return result.get("pages") if isinstance(result, dict) else None

    def write(self, brief):
        return self._write_json(brief, "Write an original, gentle picture book for the requested ageBand in months (72+ means six and up). For toddlers use repetition and one simple action per page. "
            "Use the requested language and exact page count. Follow the parent's confirmed outline when supplied. "
            "Use one or two short sentences per page, and provide JSON with title, anchor "
            "(brief stable physical appearance only) and pages (strings).")

    def _write_json(self, brief, instruction):
        payload = {
            "model": "qwen-plus",
            "response_format": {"type": "json_object"},
            "messages": [
                {"role": "system", "content": instruction},
                {"role": "user", "content": json.dumps({key: value for key, value in brief.items() if key != "voiceRevisionId"}, ensure_ascii=False)},
            ],
        }
        try:
            result = json.loads(self._request(HOST, "/compatible-mode/v1/chat/completions", body=payload, limit=128_000))
            return json.loads(result["choices"][0]["message"]["content"])
        except (KeyError, IndexError, TypeError, ValueError):
            raise APIError(502, "story_provider_response", retryable=True) from None

    def draw(self, anchor, text):
        prompt = f"{STYLE}\nConsistent character appearance: {anchor}\nCurrent scene: {text}"
        body = {"model": "wan2.6-t2i", "input": {"messages": [
            {"role": "user", "content": [{"text": prompt}]}
        ]}, "parameters": {"size": "1024*1024", "n": 1, "watermark": False}}
        try:
            result = json.loads(self._request(HOST, "/api/v1/services/aigc/multimodal-generation/generation",
                                              body=body, limit=128_000))
            parts = result["output"]["choices"][0]["message"]["content"]
            url = urlsplit(next(part["image"] for part in parts if "image" in part))
            host = url.hostname or ""
            if (url.scheme != "https" or url.port not in (None, 443) or url.username or url.password
                    or not host.endswith((".aliyuncs.com", ".alicdn.com"))):
                raise ValueError
            return self._request(host, url.path + ("?" + url.query if url.query else ""))
        except (KeyError, IndexError, StopIteration, TypeError, ValueError):
            raise APIError(502, "story_provider_response", retryable=True) from None


def configured_provider():
    selected = os.environ.get("LEVELTALES_STORY_PROVIDER", "fixture")
    if selected == "fixture":
        return MockStoryProvider()
    if selected == "dashscope":
        return DashScopeStoryProvider(os.environ.get("DASHSCOPE_API_KEY", "").strip())
    raise APIError(503, "story_provider_unconfigured")
