import os
import unittest
from unittest import mock

from server import core, identity

try:
    import jwt
    from cryptography.hazmat.primitives.asymmetric import rsa
except ImportError:
    jwt = None


class FamilyIdentityTests(unittest.TestCase):
    def setUp(self):
        self.db = core.connect(":memory:")
        self.addCleanup(self.db.close)
        core.install(self.db)
        identity.install(self.db)
        self.enterContext(mock.patch.dict(os.environ, {"LEVELTALES_APPLE_CLIENT_ID": "test.bundle"}))
        self.enterContext(mock.patch.object(identity, "verify_apple", side_effect=lambda token, *_: identity._hash(token)))

    def nonce(self):
        with self.db:
            return identity.public(self.db, "POST", "/sessions/nonce", {})[1]["nonce"]

    def login(self, name="independent-test-subject", intent="signIn", nonce=None, **extra):
        nonce = self.nonce() if nonce is None else nonce
        with self.db:
            return identity.public(self.db, "POST", "/sessions/apple",
                                   {"identityToken": name, "nonce": nonce, "intent": intent, **extra})[1]

    def verified(self, name):
        pending = self.login(name)
        with self.db:
            identity.record_adult_check(self.db, pending["registrationId"], "US", 600)
        return pending["registrationId"]

    def test_unconfigured_login_has_no_side_effect(self):
        with mock.patch.dict(os.environ, {"LEVELTALES_APPLE_CLIENT_ID": ""}), self.assertRaises(core.APIError):
            self.nonce()
        self.assertEqual(0, self.db.execute("SELECT count(*) FROM apple_nonce").fetchone()[0])

    def test_challenge_expiry_and_replay(self):
        first_nonce = self.nonce()
        self.assertEqual("verificationRequired", self.login(nonce=first_nonce)["status"])
        with self.assertRaisesRegex(core.APIError, "expired_challenge"):
            self.login(nonce=first_nonce)
        nonce = self.nonce()
        with self.db:
            self.db.execute("UPDATE apple_nonce SET expires_at = 1")
        with self.assertRaisesRegex(core.APIError, "expired_challenge"):
            self.login(nonce=nonce)

    def test_apple_subject_does_not_prove_adulthood_or_assign_family(self):
        user = "independent-test-subject"
        response = self.login(user, "create", adult=True, verified=True, role="parent")
        self.assertEqual("verificationRequired", response["status"])
        self.assertNotIn("token", response)
        self.assertEqual(0, self.db.execute("SELECT count(*) FROM family").fetchone()[0])
        with self.db:
            identity.record_adult_check(self.db, response["registrationId"], "US", 600)
        self.assertEqual("chooseFamily", self.login(user)["status"])
        created = self.login(user, "create")
        self.assertEqual("parent", core.authenticate(self.db, created["token"])["role"])
        self.assertEqual(created["familyId"], self.login(user)["familyId"])
        with self.db:
            self.db.execute("UPDATE apple_registration SET verified_until = 1")
            self.db.execute("UPDATE member SET adult_verified_until = 1")
        with self.assertRaises(core.APIError):
            core.authenticate(self.db, created["token"])
        self.assertEqual("verificationRequired", self.login(user)["status"])

    def test_invitation_binds_parent_family_recipient_and_one_acceptance(self):
        alice, bob, eve = ["synthetic-subject-" + letter for letter in "abe"]
        self.verified(alice)
        bob_id = self.verified(bob)
        self.verified(eve)
        owner = self.login(alice, "create")
        actor = core.authenticate(self.db, owner["token"])
        path = "/families/" + actor["family"] + "/invites"
        with self.assertRaises(core.APIError):
            identity.handle(self.db, actor, "POST", "/families/wrong-family/invites", {"registrationId": bob_id})
        with self.db:
            issued = identity.handle(self.db, actor, "POST", path, {"registrationId": bob_id})[1]["invitation"]
        with self.assertRaisesRegex(core.APIError, "invalid_invitation"):
            self.login(eve, "join", invitation=issued)
        joined = self.login(bob, "join", invitation=issued)
        self.assertEqual((owner["familyId"], "adult"), (joined["familyId"], joined["role"]))
        self.assertEqual(0, self.db.execute("SELECT count(*) FROM family_invite").fetchone()[0])
        with self.assertRaisesRegex(core.APIError, "already_in_family"):
            self.login(bob, "join", invitation=issued)
        with self.assertRaisesRegex(core.APIError, "parent_required"):
            identity.handle(self.db, core.authenticate(self.db, joined["token"]), "POST", path, {"registrationId": bob_id})

    def test_revoked_inviter_cannot_admit_member_or_login(self):
        alice, bob = "synthetic-subject-a", "synthetic-subject-b"
        self.verified(alice)
        bob_id = self.verified(bob)
        parent = self.login(alice, "create")
        actor = core.authenticate(self.db, parent["token"])
        with self.db:
            token = identity.handle(self.db, actor, "POST", "/families/" + actor["family"] + "/invites",
                                    {"registrationId": bob_id})[1]["invitation"]
            self.db.execute("UPDATE member SET revoked_at = 1 WHERE id = ?", (actor["member"],))
        with self.assertRaisesRegex(core.APIError, "invalid_invitation"):
            self.login(bob, "join", invitation=token)
        with self.assertRaisesRegex(core.APIError, "membership_ended"):
            self.login(alice)


@unittest.skipUnless(jwt is not None, "Optional Apple verifier requires PyJWT[crypto]")
class AppleVerifierTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.key = rsa.generate_private_key(public_exponent=65537, key_size=2048)

    def token(self, **changes):
        return jwt.encode({"iss": identity.ISSUER, "aud": "test.native", "sub": "synthetic-opaque-subject",
                           "exp": core.now() + 60, "iat": core.now(), "nonce": identity._hash("unit-nonce"),
                           **changes}, self.key, algorithm="RS256", headers={"kid": "test-key"})

    def test_verification_binds_issuer_audience_and_fresh_nonce(self):
        with mock.patch.object(identity, "_signing_key", return_value=self.key.public_key()):
            verified = identity.verify_apple(self.token(), identity._hash("unit-nonce"), "test.native")
            self.assertEqual(len(verified), 64)
            for change in ({"iss": "test.other"}, {"aud": "test.other"}, {"exp": core.now() - 1},
                           {"aud": ["test.native", "test.other"]}, {"nonce": identity._hash("stale")}):
                with self.subTest(change=change), self.assertRaisesRegex(core.APIError, "invalid_identity"):
                    identity.verify_apple(self.token(**change), identity._hash("unit-nonce"), "test.native")

    def test_untrusted_key_cannot_sign_identity(self):
        other_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        with mock.patch.object(identity, "_signing_key", return_value=other_key.public_key()), self.assertRaises(core.APIError):
            identity.verify_apple(self.token(), identity._hash("unit-nonce"), "test.native")
