from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from http.client import HTTPConnection
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
import unittest

from server import app, core


class TransportTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.files = TemporaryDirectory()
        cls.path = Path(cls.files.name) / "family.sqlite3"
        with closing(core.connect(cls.path)) as db:
            app.install(db)
            with db:
                cls.actor = core.provision(db, role="parent", adult=True)
        cls.http = app.make_server(cls.path, 0)
        cls.thread = Thread(target=cls.http.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.http.shutdown()
        cls.http.server_close()
        cls.thread.join()
        cls.files.cleanup()

    def request(self, method, path, *, raw=None, obj=None, headers=None, auth=True):
        headers = dict(headers or {})
        if obj is not None:
            raw = json.dumps(obj)
            headers["Content-Type"] = "application/json"
        if auth:
            headers["Authorization"] = "Bearer " + self.actor["token"]
        with closing(HTTPConnection("127.0.0.1", self.http.server_port, timeout=5)) as connection:
            connection.request(method, path, raw, headers)
            response = connection.getresponse()
            return response.status, dict(response.getheaders()), response.read()

    def test_private_routes_require_bearer_and_returns_no_store(self):
        status, headers, body = self.request("GET", "/v1/session", auth=False)
        self.assertEqual(status, 401)
        self.assertEqual(headers["Cache-Control"], "no-store")
        self.assertIn("requestId", json.loads(body))
        status, _, body = self.request("GET", "/v1/session")
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body)["memberId"], self.actor["memberId"])

    def test_raw_body_limits_and_rollback(self):
        status, _, _ = self.request("POST", "/v1/books", raw="x" * (app.MAX_JSON + 1))
        self.assertEqual(status, 413)
        for raw in ("[]", '{"x":1,"x":2}', '{"x":NaN}', '{"x":"\\ud800"}'):
            self.assertEqual(self.request("POST", "/v1/books", raw=raw,
                                          headers={"Content-Type":"application/json"})[0], 400)
        with closing(core.connect(self.path)) as db:
            before = db.execute("SELECT count(*) FROM book").fetchone()[0]
        bad_book = {"title": "Cat", "ageBand":"0-23", "language":"en", "pages":[{"text":"Unfinished"}]}
        self.assertEqual(self.request("POST", "/v1/books", obj=bad_book)[0], 422)
        with closing(core.connect(self.path)) as db:
            self.assertEqual(before, db.execute("SELECT count(*) FROM book").fetchone()[0])

    def test_duplicate_requests_converge_and_cannot_restore_deleted_text(self):
        data = {"title": "Cat", "ageBand":"0-23", "language":"en", "pages":[{"text":"Cat sits."}]}
        headers = {"Idempotency-Key": "first-version"}
        def create():
            return self.request("POST", "/v1/books", obj=data, headers=headers)
        with ThreadPoolExecutor(2) as pool:
            sent = [pool.submit(create) for _ in range(2)]
            replies = [f.result() for f in sent]
        self.assertEqual([201, 201], [response[0] for response in replies])
        first, second = [json.loads(response[2]) for response in replies]
        self.assertEqual(first["versionId"], second["versionId"])
        self.assertEqual(409, self.request("POST", "/v1/books", obj=dict(data,title="Dog"), headers=headers)[0])
        self.assertEqual(204, self.request("DELETE", "/v1/books/" + first["bookId"])[0])
        self.assertEqual(404, create()[0])

    def test_admin_assets_are_allowlisted(self):
        for path in app.OPS_FILES:
            status, headers, payload = self.request("GET", path, auth=False)
            self.assertEqual(200, status)
            self.assertTrue(payload)
            self.assertIn("frame-ancestors 'none'", headers["Content-Security-Policy"])
            self.assertEqual(headers["X-Content-Type-Options"], "nosniff")
        self.assertEqual(404, self.request("GET", "/core.py", auth=False)[0])
        self.assertEqual(401, self.request("POST", "/v1/admin/templates", obj={}, auth=False)[0])

    def test_each_page_range_requires_auth_and_is_bounded(self):
        status, _, _ = self.request("GET", "/v1/editions/missing/pages/1/audio",
                                     headers={"Range":"bytes=0-10"}, auth=False)
        self.assertEqual(status, 401)
        data = b"x" * (app.MAX_AUDIO_RANGE + 100)
        status, part, headers = app.audio_segment(data, "bytes=2-999999", required=True)
        self.assertEqual(206, status)
        self.assertEqual(app.MAX_AUDIO_RANGE, len(part))
        self.assertEqual(headers["Content-Range"], f"bytes 2-{1+len(part)}/{len(data)}")
        with self.assertRaises(core.APIError) as error:
            app.audio_segment(data, None, required=True)
        self.assertEqual(error.exception.status, 416)
