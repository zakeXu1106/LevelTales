"""Opt-in development provider. No durable storage or request logging."""
import os, ssl, uuid, time, ipaddress, getpass, hashlib, sys
import base64
import json
import secrets
import subprocess
import threading
from tempfile import TemporaryDirectory
from pathlib import Path
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

VERSION = "cosyvoice-v3-flash-longhuhu_v3-070"
VOICES = {VERSION: "longhuhu_v3", VERSION.replace("longhuhu", "longjielidou"): "longjielidou_v3"}
slot = threading.BoundedSemaphore(2)
key = None


def bailian(text, voice):
    import websocket
    import certifi
    token = key or os.environ.get("DASHSCOPE_API_KEY")
    if not token:
        raise RuntimeError("missing key")
    task = uuid.uuid4().hex
    ws = websocket.create_connection("wss://dashscope.aliyuncs.com/api-ws/v1/inference",
        header={"Authorization": "Bearer " + token}, timeout=15, redirect_limit=0,
        sslopt={"ca_certs": certifi.where()})
    common = dict(model="cosyvoice-v3-flash", task_group="audio", task="tts", function="SpeechSynthesizer")

    def send(action, payload):
        ws.send(json.dumps(dict(header=dict(action=action, task_id=task, streaming="duplex"), payload=payload)))

    try:
        send("run-task", dict(common, input={}, parameters=dict(voice=voice, format="mp3",
            sample_rate=24000, text_type="PlainText", rate=0.7, volume=50, pitch=1.0)))
        started = False
        data = bytearray()
        deadline = time.monotonic() + 45
        while time.monotonic() < deadline:
            frame = ws.recv()
            if isinstance(frame, bytes):
                if not started or len(data) + len(frame) > 3000000:
                    raise RuntimeError()
                data.extend(frame)
                continue
            header = json.loads(frame)["header"]
            if header["task_id"] != task:
                raise RuntimeError()
            event = header["event"]
            if event == "task-started" and not started:
                started = True
                send("continue-task", dict(common, input=dict(text=text)))
                send("finish-task", {"input": {}})
            elif event == "task-finished" and data:
                return bytes(data)
            elif event != "result-generated":
                raise RuntimeError("synthesis failed")
        raise TimeoutError()
    finally:
        ws.close()


def render(body):
    if not isinstance(body, dict) or set(body) != {"text", "version", "consent"}:
        raise ValueError()
    text = body["text"]
    if (not isinstance(body["version"], str) or body["version"] not in VOICES or body["consent"] is not True or not isinstance(text, str)
            or not 1 <= len(text.strip()) <= len(text) <= 300 or not text.isprintable()):
        raise ValueError()
    if not slot.acquire(blocking=False):
        raise RuntimeError()
    try:
        source = bailian(text, VOICES[body["version"]])
        import imageio_ffmpeg
        cmd = [imageio_ffmpeg.get_ffmpeg_exe(), "-loglevel", "error", "-f", "mp3", "-i", "pipe:0"]
        filt = "loudnorm=I=-18:LRA=7:TP=-1.5"
        first = subprocess.run(cmd + ["-loglevel", "info", "-af", filt + ":print_format=json",
                                     "-f", "null", "-"], input=source, capture_output=True, timeout=10, check=True)
        stats = json.loads(first.stderr[first.stderr.rindex(b"{"):first.stderr.rindex(b"}")+1])
        for field in ("I", "LRA", "TP", "thresh"):
            filt += ":measured_" + field + "=" + stats["input_" + field.lower()]
        filt += ":offset=" + stats["target_offset"] + ":linear=true"
        with TemporaryDirectory(prefix="bailian-") as temp:
            path = Path(temp) / "page.m4a"
            subprocess.run(cmd + ["-af", filt, "-ar", "24000", "-ac", "1", "-c:a", "aac",
                "-b:a", "64k", "-movflags", "+faststart", str(path)],
                input=source, capture_output=True, timeout=10, check=True)
            if not 1024 < path.stat().st_size < 2000000:
                raise RuntimeError()
            return {"version": body["version"], "audio": base64.b64encode(path.read_bytes()).decode()}
    finally:
        slot.release()



def serve(host):
    addr = ipaddress.IPv4Address(host)
    if not any(addr in ipaddress.ip_network(subnet) for subnet in
               ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "127.0.0.1/32"]):
        raise ValueError("Use a private Wi-Fi IPv4 address")
    pin = secrets.token_hex(16)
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
            except Exception as exc:
                print("Request failed:", type(exc).__name__, flush=True)
                return self.send_error(503)
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

    with TemporaryDirectory() as tmp:
        conf = Path(tmp) / "req.cnf"
        conf.write_text(f"[req]\ndistinguished_name=dn\nx509_extensions=ext\nprompt=no\n[dn]\nCN={addr}\n[ext]\nsubjectAltName=IP:{addr}\nextendedKeyUsage=serverAuth\n")
        crt, pem = Path(tmp)/"cert.pem", Path(tmp)/"key.pem"
        subprocess.run(["openssl","req","-x509","-newkey","rsa:2048","-nodes","-sha256","-days","1",
                        "-config",str(conf),"-keyout",str(pem),"-out",str(crt)],check=True,stderr=subprocess.PIPE)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(crt,pem)
        digest = hashlib.sha256(ssl.PEM_cert_to_DER_cert(crt.read_text())).hexdigest()
        class Service(ThreadingHTTPServer):
            def handle_error(self, request, client_address):
                if not isinstance(sys.exc_info()[1], (ConnectionError, TimeoutError, ssl.SSLError)):
                    print("Local request failed", flush=True)

            def get_request(self):
                client, peer = super().get_request()
                client.settimeout(10)
                return context.wrap_socket(client, server_side=True), peer
        with Service((str(addr),18763),Handler) as service:
            print("复制下一行到 iPhone 的配对框。请勿分享。Control+C 停止服务。", flush=True)
            print(f"{addr}|{digest}|{pin}",flush=True)
            service.serve_forever()


if __name__ == "__main__":
    key = os.environ.pop("DASHSCOPE_API_KEY", "") or getpass.getpass("百炼北京区 API Key（输入隐藏）: ").strip()
    if not key:
        sys.exit("缺少密钥")
    serve(sys.argv[1])
