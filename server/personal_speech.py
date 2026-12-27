"""Opt-in development provider. No durable storage or request logging."""
import asyncio
import base64
import json
import secrets
import subprocess
import threading
from tempfile import TemporaryDirectory
from pathlib import Path
from http.server import BaseHTTPRequestHandler, HTTPServer

VERSION = "edge-yunxia-zh-CN--4-0-v1"
slot = threading.BoundedSemaphore(2)


async def edge(text):
    import edge_tts
    source = bytearray()
    async for item in edge_tts.Communicate(text, "zh-CN-YunxiaNeural", rate="-4%").stream():
        if item["type"] == "audio":
            source.extend(item["data"])
            if len(source) > 2000000:
                raise ValueError()
    return bytes(source)


def render(body):
    if not isinstance(body, dict) or set(body) != {"text", "version", "consent"}:
        raise ValueError()
    text = body["text"]
    if (body["version"] != VERSION or body["consent"] is not True or not isinstance(text, str)
            or not 1 <= len(text.strip()) <= len(text) <= 300 or not text.isprintable()):
        raise ValueError()
    if not slot.acquire(blocking=False):
        raise RuntimeError()
    try:
        source = asyncio.run(asyncio.wait_for(edge(text), timeout=32))
        import imageio_ffmpeg
        cmd = [imageio_ffmpeg.get_ffmpeg_exe(), "-loglevel", "error", "-f", "mp3", "-i", "pipe:0"]
        filt = "loudnorm=I=-18:LRA=7:TP=-1.5"
        first = subprocess.run(cmd + ["-loglevel", "info", "-af", filt + ":print_format=json",
                                     "-f", "null", "-"], input=source, capture_output=True, timeout=10, check=True)
        stats = json.loads(first.stderr[first.stderr.rindex(b"{"):first.stderr.rindex(b"}")+1])
        for field in ("I", "LRA", "TP", "thresh"):
            filt += ":measured_" + field + "=" + stats["input_" + field.lower()]
        filt += ":offset=" + stats["target_offset"] + ":linear=true"
        with TemporaryDirectory(prefix="yunxia-") as temp:
            path = Path(temp) / "page.m4a"
            subprocess.run(cmd + ["-af", filt, "-ar", "24000", "-ac", "1", "-c:a", "aac",
                "-b:a", "64k", "-movflags", "+faststart", str(path)],
                input=source, capture_output=True, timeout=10, check=True)
            if not 1024 < path.stat().st_size < 2000000:
                raise RuntimeError()
            return {"version": VERSION, "audio": base64.b64encode(path.read_bytes()).decode()}
    finally:
        slot.release()


if __name__ == "__main__":
    pin = secrets.token_hex(5)
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            if self.path != "/voice" or self.headers.get("Authorization") != "Bearer " + pin:
                return self.send_error(403)
            try:
                size = int(self.headers.get("Content-Length", "0"))
                if not 0 < size <= 4096:
                    raise ValueError()
                payload = json.dumps(render(json.loads(self.rfile.read(size)))).encode()
            except Exception:
                return self.send_error(503)
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

    with HTTPServer(("127.0.0.1", 18763), Handler) as service:
        print("Simulator PIN:", pin, flush=True)
        service.serve_forever()
