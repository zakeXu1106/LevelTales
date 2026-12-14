from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Barrier
from types import SimpleNamespace
from unittest import TestCase
from unittest.mock import patch

from server import app, core, read_along_entitlements as entitlements


class EntitlementTests(TestCase):
    def setUp(self):
        root = Path(self.enterContext(TemporaryDirectory()))
        self.path = root / "family.db"
        self.enterContext(patch.dict("os.environ", {
            "LEVELTALES_READ_ALONG": "1", "LEVELTALES_PAID_STORIES": "15",
            "LEVELTALES_REVOCATIONS_DB": str(root / "ledger.db"),
        }))
        self.db = self.enterContext(closing(core.connect(self.path)))
        app.install(self.db)
        with self.db:
            self.parent = core.provision(self.db, role="parent", adult=True)
            self.other = core.provision(self.db, role="parent", adult=True)

    def call(self, method, endpoint, data=None, actor=None, db=None):
        return app.dispatch(db or self.db, method, "/v1" + endpoint, data or {},
                            bearer=(actor or self.parent)["token"])[1]

    def submit(self, request=None, db=None):
        return self.call("POST", "/read-along/stories", {
            "theme": "A garden", "language": "en", "pageCount": 8,
            "requestId": request or core.new_id(),
        }, db=db)

    def proof(self, **overrides):
        values = {"productId": entitlements.PRODUCT, "bundleId": entitlements.BUNDLE,
                  "type": "Non-Consumable", "inAppOwnershipType": "PURCHASED",
                  "originalTransactionId": "100001", "signedDate": 555,
                  "revocationDate": None, "appAccountToken": self.parent["familyId"]}
        return SimpleNamespace(**(values | overrides))

    def test_duplicate_and_concurrent_requests_spend_one_available_slot(self):
        gate = Barrier(2)

        def candidate():
            with closing(core.connect(self.path)) as db:
                gate.wait(timeout=5)
                try:
                    self.submit(db=db)
                    return "accepted"
                except core.APIError as error:
                    return error.code

        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(lambda _: candidate(), range(2)))
        self.assertCountEqual(results, ["accepted", "read_along_story_limit"])
        allowance = self.call("GET", "/read-along/entitlements")
        self.assertEqual((allowance["storiesUsed"], allowance["storiesReserved"]), (0, 1))
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM read_along_story").fetchone()[0], 1)

    def test_verified_purchase_restore_family_binding_and_refund(self):
        self.submit()
        with self.assertRaises(core.APIError):
            self.submit()
        with patch.object(entitlements, "verify_transaction", return_value=self.proof()):
            granted = self.call("POST", "/read-along/storekit", {"transaction": "verified"})
            self.assertTrue(granted["paid"])
            self.assertEqual(granted["storyLimit"], 15)
            self.submit()
            self.assertTrue(self.call("POST", "/read-along/storekit", {"transaction": "verified"})["paid"])
            with self.assertRaisesRegex(core.APIError, "storekit_different_family"):
                self.call("POST", "/read-along/storekit", {"transaction": "verified"}, actor=self.other)
        with patch.object(entitlements, "_decode", return_value=SimpleNamespace(
            notificationType="REFUND", data=SimpleNamespace(signedTransactionInfo="signed")
        )), patch.object(entitlements, "verify_transaction", return_value=self.proof(signedDate=900, revocationDate=800)):
            app.dispatch(self.db, "POST", "/v1/read-along/storekit-notifications", {"signedPayload": "notification"})
        self.assertFalse(self.call("GET", "/read-along/entitlements")["paid"])
        with patch.object(entitlements, "verify_transaction", return_value=self.proof()):
            self.assertFalse(self.call("POST", "/read-along/storekit", {"transaction": "old"})["paid"])
        self.assertEqual(self.call("GET", "/read-along/entitlements")["storiesReserved"], 2)

    def test_first_story_reservation_released_on_failure_and_consumed_once_on_publish(self):
        request = core.new_id()
        draft = self.submit(request)
        self.assertEqual(self.submit(request)["id"], draft["id"])
        with self.db:
            self.db.execute("UPDATE read_along_story SET state='failed',failed_stage='queued_text' WHERE id=?",
                            (draft["id"],))
        self.assertEqual(self.call("GET", "/read-along/entitlements")["storiesReserved"], 0)
        book = self.submit()
        path = "/read-along/stories/" + book["id"]
        with self.assertRaisesRegex(core.APIError, "read_along_story_limit"):
            self.call("POST", "/read-along/stories/" + draft["id"] + "/retry")
        from server import read_along_story
        while read_along_story.worker(self.db):
            pass
        self.call("POST", path + "/illustrate")
        while read_along_story.worker(self.db):
            pass
        for _ in range(2):
            self.call("POST", path + "/publish", {"confirm": True, "reviewKey": self.call("GET", path)["reviewKey"]})
        allowance = self.call("GET", "/read-along/entitlements")
        self.assertEqual((allowance["storiesUsed"], allowance["storiesReserved"]), (1, 0))
        with self.assertRaisesRegex(core.APIError, "read_along_story_limit"):
            self.submit()

    def test_report_is_parent_gated_and_ops_can_refer_it(self):
        with self.db:
            admin = core.provision(self.db, role="admin_ops", adult=True)
            child = core.provision(self.db, role="child", family=self.parent["familyId"])
        payload = {"bookId": core.new_id(), "versionId": core.new_id(), "reason": "illustration"}
        with self.assertRaises(core.APIError):
            self.call("POST", "/read-along/reports", payload, actor=child)
        report = self.call("POST", "/read-along/reports", payload)
        self.assertEqual(self.call("POST", "/read-along/reports", payload)["id"], report["id"])
        with self.assertRaises(core.APIError):
            self.call("GET", "/admin/read-along-reports")
        self.call("POST", "/admin/read-along-reports/" + report["id"], {"status": "referred"}, actor=admin)
        entries = self.call("GET", "/admin/read-along-reports", actor=admin)["items"]
        self.assertEqual(entries[0]["status"], "referred")
        self.assertNotIn("member", entries[0])

    def test_free_voice_and_bundled_narration_limits(self):
        family = self.parent["familyId"]
        version = "63b8939c-185b-44d5-8c1e-8b8479630001"
        limits = self.call("GET", "/read-along/entitlements")
        self.assertEqual((limits["voiceLimit"], limits["storyLimit"]), (1, 1))
        entitlements.require_bundled_voice(self.db, family, version)
        with self.assertRaisesRegex(core.APIError, "read_along_bundled_voice_paid"):
            entitlements.require_bundled_voice(self.db, family, version[:-1] + "2")
        with patch.object(entitlements, "snapshot", return_value={"voicesUsed": 1, "voiceLimit": 1}):
            with self.assertRaisesRegex(core.APIError, "read_along_voice_limit"):
                self.call("POST", "/voice-consents/challenges")
        with self.db:
            entitlements._apply(self.db, family, self.proof())
        entitlements.require_bundled_voice(self.db, family, version)
        self.assertGreater(self.call("GET", "/read-along/entitlements")["voiceLimit"], 1)
