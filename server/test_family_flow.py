"""Exercise the iOS client's family narration workflow against a real loopback HTTP server."""

import base64
import io
import json
import os
import subprocess
import sys
import unittest
import wave
from contextlib import closing
from http.client import HTTPConnection
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
from unittest.mock import patch

from server import app, core
from server.provider import fixture_recording


class FamilyFlowTests(unittest.TestCase):
    def setUp(self):
        temporary = TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.database = root / "family.sqlite3"
        self.media = root / "media"
        environment = patch.dict(os.environ, {
            "LEVELTALES_MEDIA_ROOT": str(self.media),
            "LEVELTALES_REVOCATIONS_DB": str(root / "revocations.sqlite3"),
        })
        environment.start()
        self.addCleanup(environment.stop)

        self.cli("seed")
        self.parent = self.cli("provision", "--role", "parent", "--verified-adult")
        self.owner = self.cli("provision", "--role", "adult", "--family", self.parent["familyId"], "--verified-adult")
        self.child = self.cli("provision", "--role", "child", "--family", self.parent["familyId"])
        self.outsider = self.cli("provision", "--role", "parent", "--verified-adult")

        self.server = app.make_server(self.database, 0)
        thread = Thread(target=self.server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def cli(self, *arguments):
        result = subprocess.run(
            [sys.executable, "-m", "server.app", "--db", str(self.database), *arguments],
            cwd=Path(__file__).resolve().parent.parent, check=True, capture_output=True, timeout=20
        )
        if result.stdout.strip():
            return json.loads(result.stdout)

    def request(self, actor, method, path, expected, *, body=None, headers=None):
        options = {"Authorization": "Bearer " + actor["token"], **(headers or {})}
        data = None
        if body is not None:
            options["Content-Type"] = "application/json"
            data = json.dumps(body).encode()
        with closing(HTTPConnection("127.0.0.1", self.server.server_port, timeout=5)) as client:
            client.request(method, path, data, options)
            response = client.getresponse()
            data = response.read()
            self.assertEqual(response.status, expected, f"{method} {path}: {data[:150]!r}")
            self.assertEqual(response.getheader("Cache-Control"), "no-store")
            if response.getheader("Content-Type") == "audio/wav":
                return data, response.getheader("Content-Range")
            return json.loads(data) if data else None

    def upload_fixture(self, purpose, seconds, challenge=None, owner=None):
        body = {"purpose": purpose, "audioBase64": base64.b64encode(fixture_recording(seconds)).decode()}
        if challenge:
            body["challengeId"] = challenge
        return self.request(owner or self.owner, "POST", "/v1/uploads", 201, body=body)["assetId"]

    def enroll(self, label="测试家人", owner=None):
        owner = owner or self.owner
        challenge_path = "/v1/voice-consents/challenges"
        self.request(self.child, "POST", challenge_path, 403, body={})
        challenge = self.request(owner, "POST", challenge_path, 201, body={})
        self.assertEqual(challenge["mode"], "fixture")
        challenge_id = challenge["challengeId"]
        consent = self.request(owner, "POST", "/v1/voice-consents", 201, body={
            "challengeId": challenge_id, "challengeAssetId": self.upload_fixture("challenge", 2, challenge_id, owner),
            "statementAssetId": self.upload_fixture("statement", 3, challenge_id, owner),
            "statementVersion": challenge["statementVersion"], "selfConfirmed": True,
        })
        voice = self.request(owner, "POST", "/v1/voices", 202, body={
            "consentId": consent["consentId"], "sampleAssetId": self.upload_fixture("sample", 12, owner=owner),
            "label": label, "selfConfirmed": True,
        })
        self.cli("worker", "--once")
        self.assertEqual(self.request(owner, "GET", "/v1/jobs/" + voice["jobId"], 200)["status"], "succeeded")
        path = "/v1/voices/" + voice["voiceId"]
        self.request(self.parent, "POST", path + "/preview", 404, body={})
        self.request(owner, "POST", path + "/activate", 409, body={"previewConfirmed": True})
        preview = self.request(owner, "POST", path + "/preview", 200, body={})
        audio, _ = self.request(owner, "GET", preview["audioUrl"], 200)
        self.assertTrue(audio.startswith(b"RIFF"))
        self.request(owner, "POST", path + "/activate", 200, body={"previewConfirmed": True})
        return consent["consentId"], voice["voiceRevisionId"]

    def render_approved_book(self, book, revision, language):
        edition_path = "/v1/versions/" + book["versionId"] + "/editions"
        settings = {"voiceRevisionId": revision, "locale": language, "speed": 1}
        self.request(self.parent, "POST", edition_path, 403, body=settings)
        self.request(self.parent, "POST", "/v1/versions/" + book["versionId"] + "/approvals", 200,
                     body={"decision": "approved", "contentHash": book["contentHash"]},
                     headers={"Idempotency-Key": "approve-" + book["versionId"]})
        shelf = "/v1/shelf/" + book["bookId"]
        for _ in range(2):
            self.request(self.parent, "PUT", shelf, 200, body={"versionId": book["versionId"]})
        shelf_items = self.request(self.child, "GET", "/v1/shelf", 200)["items"]
        self.assertEqual(sum(item["bookId"] == book["bookId"] for item in shelf_items), 1)
        edition = self.request(self.parent, "POST", edition_path, 202, body=settings)
        coalesced = self.request(self.parent, "POST", edition_path, 202, body=settings)
        self.assertEqual(edition["jobId"], coalesced["jobId"])
        self.cli("worker", "--once")
        job = self.request(self.parent, "GET", "/v1/jobs/" + edition["jobId"], 200)
        self.assertEqual((job["status"], job["completed"], job["total"]), ("succeeded", 3, 3))
        cached = self.request(self.parent, "POST", edition_path, 200, body=settings)
        self.assertEqual(edition["editionId"], cached["editionId"])
        self.assertEqual(cached["jobId"], edition["jobId"])
        manifest_path = "/v1/editions/" + edition["editionId"] + "/manifest"
        self.request(self.outsider, "GET", manifest_path, 404)
        pages = self.request(self.child, "GET", manifest_path, 200)["pages"]
        self.assertEqual([page["pageNo"] for page in pages], [1, 2, 3])
        return pages, manifest_path

    def read_page(self, page):
        data, content_range = self.request(self.child, "GET", page["audioUrl"], 206, headers={"Range": "bytes=0-43"})
        self.assertTrue(content_range.startswith("bytes 0-43/"))
        total = int(content_range.split("/")[1])
        samples, tail_range = self.request(self.child, "GET", page["audioUrl"], 206,
                                         headers={"Range": f"bytes=44-{total-1}"})
        self.assertEqual(tail_range, f"bytes 44-{total-1}/{total}")
        with wave.open(io.BytesIO(data + samples), "rb") as wav:
            self.assertEqual(wav.getnchannels(), 1)
            self.assertGreater(wav.getnframes(), 0)
            self.assertAlmostEqual(wav.getnframes() * 1000 / wav.getframerate(), page["durationMs"], delta=1)

    def test_one_family_voice_across_books_then_revoke_at_next_audio_range(self):
        consent_id, revision = self.enroll()
        voices = self.request(self.parent, "GET", "/v1/voices", 200)["voices"]
        self.assertEqual([(v["voiceRevisionId"], v["owned"]) for v in voices], [(revision, False)])
        originals = self.request(self.parent, "GET", "/v1/catalog", 200)["items"]
        english = next(book for book in originals if book["title"] == "Pip and the Little Seed")
        chinese = self.request(self.parent, "POST", "/v1/books", 201, body={
            "title": "小船", "language": "zh-Hans", "ageBand": "24-47",
            "pages": [{"text": text} for text in ["小船来了。", "蓝色的小船慢慢摇。", "小船轻轻停下。"]],
        }, headers={"Idempotency-Key": "book-local-revision-1"})
        books = [(english, "en-US"), (chinese, "zh-CN")]
        editions = []
        for book, language in books:
            pages, manifest_path = self.render_approved_book(book, revision, language)
            for page in pages:
                self.read_page(page)
            editions.append((pages, manifest_path))

        revoke = f"/v1/voice-consents/{consent_id}/revoke"
        self.request(self.parent, "POST", revoke, 404, body={})
        receipt = self.request(self.owner, "POST", revoke, 202, body={})
        for pages, manifest_path in editions:
            self.request(self.child, "GET", manifest_path, 409)
            for page in pages:
                self.request(self.child, "GET", page["audioUrl"], 409, headers={"Range": "bytes=44-99"})
        self.cli("worker", "--once")
        report = self.request(self.owner, "GET", "/v1/jobs/" + receipt["jobId"], 200)
        self.assertEqual((report["kind"], report["status"]), ("deletion", "succeeded"))
        self.assertEqual(list(self.media.glob("*.wav")), [])
        self.assertEqual(len(self.request(self.child, "GET", "/v1/shelf", 200)["items"]), 2)

    def test_delete_account_revokes_its_voice_and_enqueues_physical_cleanup(self):
        consent, revision = self.enroll()
        book = next(book for book in self.request(self.parent, "GET", "/v1/catalog", 200)["items"]
                    if book["title"] == "Pip and the Little Seed")
        pages, manifest = self.render_approved_book(book, revision, "en-US")
        body = {"confirm": True, "requestId": core.new_id()}
        expected = {"status": "deleted", "voiceCleanupPending": True}
        self.request(self.owner, "POST", "/v1/account/deletion-requests", 200, body=body)
        self.assertEqual(self.request(self.owner, "DELETE", "/v1/account/me", 202, body=body), expected)
        self.request(self.owner, "DELETE", "/v1/account/me", 401, body=body)
        self.request(self.owner, "GET", "/v1/session", 401)
        self.request(self.child, "GET", manifest, 409)
        self.request(self.child, "GET", pages[0]["audioUrl"], 409, headers={"Range": "bytes=0-43"})
        self.assertEqual(len(self.request(self.child, "GET", "/v1/shelf", 200)["items"]), 1)
        self.cli("worker", "--once")
        with closing(core.connect(self.database)) as db:
            job = db.execute("SELECT id,status FROM voice_job WHERE kind='deletion' AND target_id=?", (consent,)).fetchone()
            self.assertEqual(job["status"], "succeeded")
            item = db.execute("SELECT completed_at FROM voice_deletion_item WHERE job_id=? AND kind='provider'",
                              (job["id"],)).fetchone()
            self.assertIsNotNone(item["completed_at"])
            self.assertIsNotNone(db.execute("SELECT id FROM voice_audit WHERE action='member_revoked' AND target_id=?",
                                            (consent,)).fetchone())
        self.assertEqual(list(self.media.glob("*.wav")), [])


    def test_two_narrations_of_same_version_only_list_active_family_editions(self):
        first_consent, first_voice = self.enroll("测试旁白一")
        _, second_voice = self.enroll("测试旁白二")
        book = next(item for item in self.request(self.parent, "GET", "/v1/catalog", 200)["items"]
                    if item["title"] == "Pip and the Little Seed")
        path = "/v1/versions/" + book["versionId"] + "/editions"
        self.assertEqual(self.request(self.child, "GET", path, 200)["items"], [])
        _, first_manifest = self.render_approved_book(book, first_voice, "en-US")
        second = self.request(self.parent, "POST", path, 202, body={
            "voiceRevisionId": second_voice, "locale": "en-US", "speed": 1,
        })
        self.assertEqual(len(self.request(self.child, "GET", path, 200)["items"]), 1)
        self.cli("worker", "--once")
        voices = self.request(self.child, "GET", path, 200)["items"]
        self.assertEqual({item["label"] for item in voices}, {"测试旁白一", "测试旁白二"})
        self.assertEqual(self.request(self.outsider, "GET", path, 200)["items"], [])

        self.request(self.owner, "POST", f"/v1/voice-consents/{first_consent}/revoke", 202, body={})
        self.request(self.child, "GET", first_manifest, 409)
        remaining = self.request(self.child, "GET", path, 200)["items"]
        self.assertEqual(len(remaining), 1)
        self.assertEqual(remaining[0]["editionId"], second["editionId"])
        self.assertEqual(remaining[0]["label"], "测试旁白二")
        self.assertEqual(remaining[0]["voiceIds"], [self.request(
            self.owner, "GET", "/v1/voices", 200)["voices"][0]["voiceId"]])
        manifest = self.request(self.child, "GET", f'/v1/editions/{second["editionId"]}/manifest', 200)
        for page in manifest["pages"]:
            self.read_page(page)


    def test_mixed_cast_requires_each_owner_then_can_revoke_one_page_grant(self):
        other_owner = self.cli("provision", "--role", "adult", "--family", self.parent["familyId"],
                               "--verified-adult")
        _, primary = self.enroll("测试旁白一")
        _, character = self.enroll("测试旁白二", owner=other_owner)
        book = next(item for item in self.request(self.parent, "GET", "/v1/catalog", 200)["items"]
                    if item["title"] == "Pip and the Little Seed")
        _, single_manifest = self.render_approved_book(book, primary, "en-US")
        version = "/v1/versions/" + book["versionId"]
        mixed = {"voiceRevisionId": primary, "pageVoiceRevisionIds": {"2": character}, "locale": "en-US"}
        result = self.request(self.parent, "POST", version + "/editions", 409, body=mixed)
        self.assertEqual(result["code"], "cast_grant_required")
        grants = self.request(self.parent, "POST", version + "/cast-grants", 200, body=mixed)["items"]
        self.assertEqual([(item["pageNo"], item["status"]) for item in grants],
                         [(1, "pending"), (2, "pending"), (3, "pending")])
        self.assertEqual(self.request(self.child, "GET", "/v1/cast-grants", 403)["code"],
                         "adult_verification_required")
        primary_inbox = self.request(self.owner, "GET", "/v1/cast-grants", 200)["items"]
        character_inbox = self.request(other_owner, "GET", "/v1/cast-grants", 200)["items"]
        self.assertEqual({item["pageNo"] for item in primary_inbox}, {1, 3})
        self.assertEqual([item["pageNo"] for item in character_inbox], [2])
        self.assertEqual(character_inbox[0]["text"], book["pages"][1]["text"])
        character_grant = "/v1/cast-grants/" + character_inbox[0]["grantId"]
        self.request(self.parent, "POST", character_grant + "/approve", 404, body={})
        self.request(self.owner, "POST", character_grant + "/approve", 404, body={})
        for item in primary_inbox:
            self.request(self.owner, "POST", "/v1/cast-grants/" + item["grantId"] + "/approve", 200, body={})
        self.request(self.parent, "POST", version + "/editions", 409, body=mixed)
        self.request(other_owner, "POST", character_grant + "/approve", 200, body={})

        edition = self.request(self.parent, "POST", version + "/editions", 202, body=mixed)
        self.cli("worker", "--once")
        manifest_url = "/v1/editions/" + edition["editionId"] + "/manifest"
        pages = self.request(self.child, "GET", manifest_url, 200)["pages"]
        for page in pages:
            self.read_page(page)
        items = self.request(self.child, "GET", version + "/editions", 200)["items"]
        listed = next(item for item in items if item["editionId"] == edition["editionId"])
        self.assertEqual(listed["castLabels"], ["测试旁白一", "测试旁白二"])
        self.request(other_owner, "POST", character_grant + "/revoke", 200, body={})
        self.request(self.child, "GET", manifest_url, 409)
        self.request(self.child, "GET", pages[0]["audioUrl"], 409, headers={"Range": "bytes=44-99"})
        self.request(self.child, "GET", single_manifest, 200)
        self.assertNotIn(edition["editionId"], {
            item["editionId"] for item in self.request(self.child, "GET", version + "/editions", 200)["items"]
        })
