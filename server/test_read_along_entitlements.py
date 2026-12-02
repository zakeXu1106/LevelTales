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
        first = core.new_id()
        self.assertEqual(self.submit(first)["id"], self.submit(first)["id"])
        self.submit()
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
        self.assertEqual(self.call("GET", "/read-along/entitlements")["storiesUsed"], 3)
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM read_along_story").fetchone()[0], 3)

    def test_verified_purchase_restore_family_binding_and_refund(self):
        for _ in range(3):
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
        self.assertEqual(self.call("GET", "/read-along/entitlements")["storiesUsed"], 4)

    def test_free_voice_and_bundled_narration_limits(self):
        family = self.parent["familyId"]
        version = "63b8939c-185b-44d5-8c1e-8b8479630001"
        limits = self.call("GET", "/read-along/entitlements")
        self.assertEqual((limits["voiceLimit"], limits["storyLimit"]), (1, 3))
        with self.assertRaisesRegex(core.APIError, "read_along_bundled_voice_paid"):
            entitlements.require_bundled_voice(self.db, family, version)
        with patch.object(entitlements, "snapshot", return_value={"voicesUsed": 1, "voiceLimit": 1}):
            with self.assertRaisesRegex(core.APIError, "read_along_voice_limit"):
                self.call("POST", "/voice-consents/challenges")
        with self.db:
            entitlements._apply(self.db, family, self.proof())
        entitlements.require_bundled_voice(self.db, family, version)
        self.assertGreater(self.call("GET", "/read-along/entitlements")["voiceLimit"], 1)
