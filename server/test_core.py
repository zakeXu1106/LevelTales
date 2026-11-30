import unittest
from unittest.mock import patch

from server import core, voice


class CatalogTests(unittest.TestCase):
    def setUp(self):
        self.db = core.connect(":memory:")
        self.addCleanup(self.db.close)
        core.install(self.db)
        voice.install(self.db)
        self.parent = self.actor("parent")
        self.child = self.actor("child", self.parent["family"])
        self.other = self.actor("parent")
        self.editor = self.actor("admin_editor")
        self.reviewer = self.actor("admin_reviewer")
        self.content = {"title": "A Little Bird", "language": "en", "ageBand": "24-47",
                        "pages": [{"text": "Bird sits in a tree."}]}

    def actor(self, role, family=None):
        issued = core.provision(self.db, role=role, family=family, adult=role != "child")
        return core.authenticate(self.db, issued["token"])

    def request(self, actor, method, path, body=None, **kwargs):
        with self.db:
            return core.handle(self.db, actor, method, path, body or {}, **kwargs)[1]

    def denied(self, status, *args, **kwargs):
        with self.assertRaises(core.APIError) as caught:
            self.request(*args, **kwargs)
        self.assertEqual(status, caught.exception.status)

    def test_private_approval_exact_content_and_family_visibility(self):
        book = self.request(self.parent, "POST", "/books", self.content)
        detail = "/books/{bookId}/versions/{versionId}".format(**book)
        approve = "/versions/{versionId}/approvals".format(**book)
        self.denied(404, self.child, "GET", detail)
        self.denied(404, self.other, "GET", detail)
        self.denied(403, self.child, "POST", approve, {"decision": "approved", "contentHash": book["contentHash"]})
        self.denied(409, self.parent, "POST", approve, {"decision": "approved", "contentHash": "incorrect"})
        self.request(self.parent, "POST", approve, {"decision": "approved", "contentHash": book["contentHash"]})
        self.assertTrue(self.request(self.child, "GET", detail)["familyApproved"])
        for _ in range(2):
            self.request(self.parent, "PUT", "/shelf/" + book["bookId"])
        self.assertEqual(1, len(self.request(self.child, "GET", "/shelf")["items"]))
        self.assertEqual([], self.request(self.other, "GET", "/shelf")["items"])
        new_version = "/books/{bookId}/versions".format(**book)
        self.denied(409, self.parent, "POST", new_version, self.content, if_match='"wrong"')
        updated = self.request(self.parent, "POST", new_version, dict(self.content, title="Bird Returns"),
                               if_match=book["contentHash"])
        self.assertNotEqual(updated["versionId"], book["versionId"])
        self.denied(404, self.child, "GET", detail)
        self.denied(404, self.child, "GET", "/books/{bookId}/versions/{versionId}".format(**updated))

    def test_moderation_checks_inputs_before_writing(self):
        with self.db:
            self.db.execute("SELECT 1")
        for text in ("Call 555-111-1234.", "Buy now!", "请输入家庭住址。", "Unfinished"):
            with self.subTest(text=text):
                self.denied(422, self.parent, "POST", "/books", dict(self.content, pages=[{"text": text}]))
        self.assertEqual(0, self.db.execute("SELECT count(*) FROM book").fetchone()[0])

    def test_seed_is_idempotent_and_matches_native_version_ids(self):
        with self.db:
            core.seed_demo(self.db)
            core.install(self.db)
            core.seed_demo(self.db)
        self.assertEqual(3, len(self.request(self.parent, "GET", "/catalog")["items"]))
        book = self.request(self.parent, "GET", "/books/31e74a08-7442-47ae-b067-d2d73b709901/"
                            "versions/31e74a08-7442-47ae-b067-d2d73b709911")
        self.assertEqual("Pip and the Little Seed", book["title"])
        self.assertEqual(3, len(book["pages"]))
        page = self.request(self.parent, "GET", "/catalog", query={"limit": "1"})
        next_page = self.request(self.parent, "GET", "/catalog", query={"cursor": page["nextCursor"]})
        self.assertEqual(2, len(next_page["items"]))

    def test_editor_review_and_license_withdrawal_apply_to_derivatives(self):
        grant = self.request(self.editor, "POST", "/admin/licenses",
                             {"holder": "Studio", "source": "Original", "regions": ["US"],
                              "startsAt": core.now() - 5, "endsAt": core.now() + 120,
                              "canNarrate": False, "canAdapt": True})
        template = self.request(self.editor, "POST", "/admin/templates", dict(self.content, **grant))
        action = "/admin/versions/{versionId}/".format(**template)
        self.denied(409, self.reviewer, "POST", action + "publish")
        self.denied(403, self.editor, "POST", action + "review")
        self.request(self.reviewer, "POST", action + "review", {"contentHash": template["contentHash"], "decision": "approved"})
        self.request(self.reviewer, "POST", action + "publish")
        foreign_region = dict(self.parent, region="CA")
        self.assertFalse(self.request(foreign_region, "GET", "/catalog")["items"])
        with patch("server.core.now", return_value=core.now()+180):
            self.assertFalse(self.request(self.parent, "GET", "/catalog")["items"])
        derived = self.request(self.parent, "POST", "/books", dict(self.content, templateId=template["bookId"]))
        self.request(self.parent, "POST", "/versions/{versionId}/approvals".format(**derived),
                     {"contentHash": derived["contentHash"], "decision": "approved"})
        with self.assertRaises(core.APIError):
            core.check_version(self.db, self.parent, derived["versionId"], for_audio=True)
        self.request(self.reviewer, "POST", action + "withdraw")
        self.denied(404, self.parent, "GET", "/books/{bookId}/versions/{versionId}".format(**derived))

    def test_logout_and_age_verification_expiry(self):
        with self.db:
            issued = core.provision(self.db, role="adult", adult=True, adult_verification_ttl=20)
        actor = core.authenticate(self.db, issued["token"])
        with patch("server.core.now", return_value=core.now() + 21), self.assertRaises(core.APIError):
            core.authenticate(self.db, issued["token"])
        self.request(actor, "DELETE", "/sessions/current")
        with self.assertRaises(core.APIError):
            core.authenticate(self.db, issued["token"])
