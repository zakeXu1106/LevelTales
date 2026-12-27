"""Loopback-only private development service. Start with python3 -m server.app --help."""
import argparse
from contextlib import closing
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import time
from urllib.parse import parse_qsl, urlsplit

from . import read_along_discovery, read_along_narration, read_along_system_story, core, identity, read_along_entitlements, read_along_reports, read_along_story, voice
from .core import APIError

MAX_UPLOAD_JSON = 8 * 1024 * 1024 + 4096
MAX_JSON = 128 * 1024
MAX_AUDIO_RANGE = 65536
OPS_FILES = {"/ops": ("ops.html", "text/html; charset=utf-8"),
             "/ops.css": ("ops.css", "text/css; charset=utf-8"),
             "/ops.js": ("ops.js", "text/javascript; charset=utf-8")}


def install(db):
    core.install(db)
    identity.install(db)
    read_along_reports.install(db)
    read_along_story.install(db)
    read_along_entitlements.install(db)
    voice.install(db)


def _encode(value):
    return json.dumps(value, ensure_ascii=False, allow_nan=False, separators=(",", ":"), sort_keys=True).encode()


def _unique_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate key")
        result[key] = value
    return result


def _parse_json(raw):
    try:
        body = json.loads(raw.decode(), object_pairs_hook=_unique_keys)
        # Reject non-finite numbers, invalid Unicode and excessive nesting before dispatch.
        _encode(body)
    except (ValueError, UnicodeError, RecursionError):
        raise APIError(400, "invalid_json") from None
    if not isinstance(body, dict):
        raise APIError(400, "json_object_required")
    if any(key.endswith("Id") and value is not None and
           (not isinstance(value, str) or len(value) > 180) for key, value in body.items()):
        raise APIError(400, "invalid_identifier")
    return body


def _idempotent_book(db, actor, path, method, body, if_match, key):
    """Keep the receipt only. On replay read current permissions and content again."""
    if not re.fullmatch(r"[A-Za-z0-9._:-]{1,128}", key):
        raise APIError(400, "invalid_idempotency_key")
    fingerprint = sha256(_encode([path, method, body, if_match])).hexdigest()
    member = actor["member"]
    db.execute("DELETE FROM idempotency WHERE expires_at <= ?", (core.now(),))
    saved = db.execute("SELECT * FROM idempotency WHERE member_id = ? AND key = ?",
                       (member, key)).fetchone()
    if saved:
        if saved["fingerprint"] != fingerprint:
            raise APIError(409, "idempotency_conflict")
        book, version = json.loads(saved["response"])
        _, fresh = core.handle(db, actor, "GET", f"/books/{book}/versions/{version}", {})
        return saved["status"], fresh
    status, result = core.handle(db, actor, method, path, body, if_match=if_match)
    db.execute("INSERT INTO idempotency VALUES (?, ?, ?, ?, ?, ?)",
               (member, key, fingerprint, status, json.dumps([result["bookId"], result["versionId"]]),
                core.now() + core.MAX_SESSION_SECONDS))
    return status, result


def dispatch(db, method, target, body, *, bearer=None, key=None, if_match=None):
    parsed = urlsplit(target)
    if parsed.scheme or parsed.netloc or parsed.fragment or not parsed.path.startswith("/v1/"):
        raise APIError(404, "not_found")
    path = parsed.path[3:]
    if not re.fullmatch(r"(?:/[A-Za-z0-9._~-]+)+", path):
        raise APIError(404, "not_found")
    try:
        pairs = parse_qsl(parsed.query, keep_blank_values=True, max_num_fields=12)
        if len(dict(pairs)) != len(pairs):
            raise ValueError("duplicate")
    except ValueError:
        raise APIError(400, "invalid_query") from None

    if path == "/personal-speech" and method == "POST":
        if os.environ.get("LEVELTALES_DEV_BAILIAN") != "1":
            raise APIError(404, "not_found")
        from . import personal_speech
        with db:
            core._parent(core.authenticate(db, bearer))
        try:
            return 200, personal_speech.render(body)
        except ValueError:
            raise APIError(400, "invalid_speech") from None
        except Exception:
            raise APIError(503, "speech_unavailable") from None

    with db:
        # Authentication, authorization and mutation share a single database snapshot.
        # Preview reads also record the owner's acknowledgement.
        writing = method != "GET" or path.endswith(("/preview", "/original"))
        db.execute("BEGIN IMMEDIATE" if writing else "BEGIN")
        if method == "POST" and path in {"/sessions/nonce", "/sessions/apple"}:
            result = identity.public(db, method, path, body)
        elif method == "POST" and path == "/account/deletion-status":
            result = identity.account_deletion_status(db, body)
        elif method == "POST" and path == "/read-along/storekit-notifications":
            result = read_along_entitlements.notification(db, body)
        else:
            actor = core.authenticate(db, bearer)
            if method == "GET" and path == "/read-along/discovery" and actor["family"]:
                return 200, read_along_discovery.editorial_configuration()
            narration = read_along_narration.handle(actor, method, path, dict(pairs))
            if narration is not None:
                return narration
            system = read_along_system_story.handle(db, actor, method, path, dict(pairs))
            if system is not None:
                return system
            if key and method == "POST" and (
                path == "/books" or re.fullmatch(r"/books/[^/]+/versions|/versions/[^/]+/approvals", path)
            ):
                return _idempotent_book(db, actor, path, method, body, if_match, key)
            result = core.handle(db, actor, method, path, body, query=dict(pairs), if_match=if_match)
            if result is None:
                result = voice.handle(db, actor, method, path, body)
            if result is None:
                result = identity.handle(db, actor, method, path, body)
            if result is None:
                result = read_along_story.handle(db, actor, method, path, body)
            if result is None:
                result = read_along_entitlements.handle(db, actor, method, path, body)
            if result is None:
                result = read_along_reports.handle(db, actor, method, path, body)
        if result is None:
            raise APIError(404, "not_found")
        return result


def audio_segment(data, header, *, required):
    if not header and not required:
        return 200, data, {"Accept-Ranges": "bytes"}
    match = re.fullmatch(r"bytes=(\d{1,14})-(\d{1,14})?", header or "", re.ASCII)
    if not match:
        raise APIError(416, "bounded_audio_range_required")
    start = int(match[1])
    end = int(match[2]) if match[2] else start + MAX_AUDIO_RANGE - 1
    if start >= len(data) or end < start:
        raise APIError(416, "invalid_audio_range")
    end = min(end, start + MAX_AUDIO_RANGE - 1, len(data) - 1)
    return 206, data[start:end + 1], {"Content-Range": f"bytes {start}-{end}/{len(data)}", "Accept-Ranges": "bytes"}


class Handler(BaseHTTPRequestHandler):
    server_version = "LevelTales"
    sys_version = ""
    timeout = 15

    def log_message(self, *args):
        # Paths may include invitation tokens. Never record URLs, headers, audio or story text.
        pass

    def _response(self, status, data=b"", content_type="application/json", headers=None):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _body(self):
        if self.headers.get("Transfer-Encoding") or len(self.headers.get_all("Content-Length", [])) > 1:
            raise APIError(400, "invalid_message_length")
        length = self.headers.get("Content-Length", "0")
        if not re.fullmatch("[0-9]{1,12}", length):
            raise APIError(400, "invalid_message_length")
        length = int(length)
        limit = MAX_UPLOAD_JSON if self.path == "/v1/uploads" else MAX_JSON
        if length > limit:
            raise APIError(413, "request_too_large")
        if not length:
            return {}
        if self.command == "GET" or self.headers.get_content_type() != "application/json":
            raise APIError(415, "json_required")
        return _parse_json(self.rfile.read(length))

    def _run(self):
        try:
            audition = re.fullmatch(r"/voice-audition/([A-Za-z0-9_-]{43})(/audio)?", self.path)
            if self.command == "GET" and audition:
                with closing(core.connect(self.server.db_path)) as db:
                    clip = voice.shared_audition(db, audition[1])
                if audition[2]:
                    status, data, extra = audio_segment(clip, self.headers.get("Range"), required=False)
                    self._response(status, data, "audio/wav", extra)
                else:
                    document = ("<!doctype html><html lang='zh-CN'><meta charset='utf-8'>"
                                "<meta name='viewport' content='width=device-width,initial-scale=1'>"
                                "<title>小芽伴读试听</title><h1>小芽伴读</h1><p>AI 合成声音试听</p>"
                                f"<audio controls preload='none' src='/voice-audition/{audition[1]}/audio'></audio></html>")
                    self._response(200, document.encode(), "text/html; charset=utf-8",
                                   {"Content-Security-Policy": "default-src 'none'; media-src 'self'; frame-ancestors 'none'"})
                return
            if self.command == "GET" and self.path in OPS_FILES:
                name, mime = OPS_FILES[self.path]
                data = Path(__file__).with_name(name).read_bytes()
                policy = "default-src 'self'; connect-src 'self'; object-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
                self._response(200, data, mime, {"Content-Security-Policy": policy})
                return
            if len(self.path) > 4096:
                raise APIError(414, "request_target_too_long")
            body = self._body()
            auth = self.headers.get("Authorization", "")
            bearer = auth[7:] if auth.startswith("Bearer ") else None
            with closing(core.connect(self.server.db_path)) as db:
                status, payload = dispatch(db, self.command, self.path, body, bearer=bearer,
                                           key=self.headers.get("Idempotency-Key"), if_match=self.headers.get("If-Match"))
            if isinstance(payload, bytes):
                required = urlsplit(self.path).path.endswith("/audio")
                status, data, extra = audio_segment(payload, self.headers.get("Range"), required=required)
                self._response(status, data, "audio/wav", extra)
            else:
                self._response(status, _encode(payload) if payload is not None else b"")
        except APIError as error:
            self._response(error.status, _encode({"code": error.code, "retryable": error.retryable,
                                                  "requestId": core.new_id()}))
        except sqlite3.OperationalError:
            self._response(503, _encode({"code": "storage_unavailable", "retryable": True,
                                         "requestId": core.new_id()}))
        except (BrokenPipeError, ConnectionResetError, TimeoutError):
            pass
        except Exception:
            self._response(500, _encode({"code": "internal_error", "retryable": False, "requestId": core.new_id()}))

    do_GET = do_POST = do_PUT = do_DELETE = _run


def make_server(db_path, port):
    http = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    http.db_path = str(db_path)
    return http


def review_voice_recordings(db, revision_id):
    if not sys.stdin.isatty():
        raise ValueError("recording review requires an interactive operator terminal")
    with db:
        db.execute("BEGIN")
        row, phrase, binding, recordings = voice.recording_review(db, revision_id)
    print("Expected challenge:", phrase)
    print("Expected authorization statement:", voice.STATEMENT)
    if db.execute("SELECT 1 FROM voice_comparison WHERE revision=?", (revision_id,)).fetchone():
        print("Expected comparison passage:", voice.AB_TEXT)
    print("Verify the adult's identity independently and confirm the same speaker in all recordings.")
    for name in ("challenge", "statement", "sample"):
        print("Playing:", name, flush=True)
        subprocess.run(["ffplay", "-f", "wav", "-autoexit", "-nodisp", "-loglevel", "error", "-i", "pipe:0"],
                       input=recordings[name], check=True, timeout=90)
    choice = input("Type 'approve' after verifying all recordings, or 'revoke' if authorization cannot be verified: ")
    if choice == "approve":
        voice.attest_recording(db, revision_id, binding)
        print("Review recorded. Voice creation is now queued.")
    elif choice == "revoke":
        with voice.write_transaction(db):
            actor = voice.member_actor(db, row["family_id"], row["owner_member_id"])
            consent = voice.owner_consent(db, actor, row["consent_id"])
            voice.revoke_consent(db, actor, consent, action="recording_review_rejected")
        print("Consent revoked. Deletion queued.")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--db", default="var/family.sqlite3")
    commands = parser.add_subparsers(dest="command", required=True)
    serve = commands.add_parser("serve", help="listen on loopback only")
    serve.add_argument("--port", type=int, default=8765)
    worker = commands.add_parser("worker", help="process voice and deletion jobs")
    worker.add_argument("--once", action="store_true", help="drain currently available work and exit")
    record = commands.add_parser("review-recording", help="verify a pending real voice enrollment locally with ffplay")
    record.add_argument("--revision", required=True)
    commands.add_parser("check-cosyvoice", help="check older active CosyVoice models without synthesizing audio")
    commands.add_parser("seed", help="install original, licensed demo books")
    commands.add_parser("seed-read-along", help="install read-along books, including earlier editions")
    provision = commands.add_parser("provision", help="issue a private, temporary test credential")
    provision.add_argument("--role", choices=sorted(core.ROLES), required=True)
    provision.add_argument("--verified-adult", action="store_true",
                           help="operator confirms independently verified adult identity")
    provision.add_argument("--region", default="US")
    provision.add_argument("--family")
    provision.add_argument("--member")
    provision.add_argument("--ttl", type=int, default=3600)
    args = parser.parse_args(argv)
    os.umask(0o077)
    database = Path(args.db).resolve()
    database.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    os.environ.setdefault("LEVELTALES_MEDIA_ROOT", str(database.parent / "media"))
    with closing(core.connect(database)) as db:
        db.execute("PRAGMA journal_mode = WAL")
        install(db)
        if args.command == "seed":
            with db:
                print(json.dumps(core.seed_demo(db)))
        elif args.command == "seed-read-along":
            with db:
                print(json.dumps(core.seed_read_along(db)))
        elif args.command == "provision":
            try:
                with db:
                    result = core.provision(db, role=args.role, family=args.family, member=args.member,
                                            region=args.region, adult=args.verified_adult, ttl=args.ttl)
                print(json.dumps(result))
            except (ValueError, APIError) as error:
                parser.error(str(error))
        elif args.command == "worker":
            while True:
                voice_count = voice.worker(db, max_jobs=10)
                plan_work = read_along_story.plan_worker(db)
                story_work = read_along_story.worker(db)
                revoice_work = read_along_story.revoice_worker(db)
                system_work = read_along_system_story.worker(db)
                if voice_count or plan_work or story_work or revoice_work or system_work:
                    continue
                if args.once:
                    break
                time.sleep(0.5)
        elif args.command == "check-cosyvoice":
            from .provider import ProviderError
            try:
                print(json.dumps(voice.probe_provider_voices(db)))
            except ProviderError as error:
                parser.error(error.code)
        elif args.command == "review-recording":
            try:
                review_voice_recordings(db, args.revision)
            except (APIError, ValueError, OSError, subprocess.SubprocessError) as error:
                parser.error(str(error))
        else:
            with make_server(database, args.port) as http:
                print(f"LevelTales: http://127.0.0.1:{http.server_port}", flush=True)
                http.serve_forever()


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
