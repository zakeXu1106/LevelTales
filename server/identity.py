"""Optional Sign in with Apple and independently verified family enrollment."""
import argparse
import hashlib
import os
import re
import secrets
import threading

from . import core

ISSUER = "https://appleid.apple.com"
KEYS_URL = ISSUER + "/auth/keys"
_NONCE_TTL = 300
_INVITE_TTL = 900
_apple_keys = None
_key_lock = threading.Lock()


def install(db):
    db.executescript("""
        CREATE TABLE IF NOT EXISTS apple_nonce (
            digest TEXT PRIMARY KEY, expires_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS apple_registration (
            id TEXT PRIMARY KEY, subject_hash TEXT UNIQUE NOT NULL,
            member_id TEXT UNIQUE REFERENCES member(id), verified_until INTEGER,
            region TEXT, created_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS family_invite (
            digest TEXT PRIMARY KEY, family_id TEXT NOT NULL REFERENCES family(id),
            inviter_id TEXT NOT NULL REFERENCES member(id),
            recipient_id TEXT UNIQUE NOT NULL REFERENCES apple_registration(id),
            expires_at INTEGER NOT NULL
        );
    """)


def _hash(s):
    return hashlib.sha256(s.encode()).hexdigest()


def _audience():
    audience = os.getenv("LEVELTALES_APPLE_CLIENT_ID", "").strip()
    if not audience:
        raise core.APIError(503, "apple_login_unconfigured")
    return audience


def _signing_key(token):
    import jwt

    global _apple_keys
    with _key_lock:
        if _apple_keys is None:
            _apple_keys = jwt.PyJWKClient(KEYS_URL, timeout=4)
        return _apple_keys.get_signing_key_from_jwt(token).key


def verify_apple(token, expected_nonce, audience):
    """Only trust Apple's RSA key set and the server's configured native client."""
    try:
        import jwt
    except ImportError:
        raise core.APIError(503, "apple_verifier_unavailable") from None
    try:
        header = jwt.get_unverified_header(token)
        if header.get("alg") != "RS256" or not isinstance(header.get("kid"), str):
            raise core.APIError(401, "invalid_identity")
        claims = jwt.decode(
            token, _signing_key(token), algorithms=["RS256"], audience=audience, issuer=ISSUER,
            options={"strict_aud": True, "require": ["sub", "iat", "exp", "iss", "aud", "nonce"]},
        )
    except jwt.PyJWKClientConnectionError:
        raise core.APIError(503, "apple_keys_unavailable", retryable=True) from None
    except (jwt.PyJWTError, TypeError, ValueError):
        raise core.APIError(401, "invalid_identity") from None
    nonce = claims.get("nonce")
    if not isinstance(nonce, str) or not re.fullmatch("[0-9a-f]{64}", nonce) or not secrets.compare_digest(nonce, expected_nonce):
        raise core.APIError(401, "invalid_identity")
    if not isinstance(claims["sub"], str) or not (1 <= len(claims["sub"]) <= 255):
        raise core.APIError(401, "invalid_identity")
    return _hash(ISSUER + "\0" + audience + "\0" + claims["sub"])


def _challenge(db):
    db.execute("DELETE FROM apple_nonce WHERE expires_at <= ?", (core.now(),))
    if db.execute("SELECT COUNT(*) FROM apple_nonce").fetchone()[0] >= 512:
        raise core.APIError(429, "challenge_limit", retryable=True)
    nonce = secrets.token_urlsafe(32)
    expiry = core.now() + _NONCE_TTL
    db.execute("INSERT INTO apple_nonce VALUES (?, ?)", (_hash(nonce), expiry))
    return 201, {"nonce": nonce, "expiresAt": expiry}


def _registration(db, subject):
    row = db.execute("SELECT * FROM apple_registration WHERE subject_hash = ?", (subject,)).fetchone()
    if row:
        return row
    identifier = core.new_id()
    db.execute("INSERT INTO apple_registration(id, subject_hash, created_at) VALUES (?, ?, ?)",
               (identifier, subject, core.now()))
    return db.execute("SELECT * FROM apple_registration WHERE id = ?", (identifier,)).fetchone()


def _redeem_invite(db, registration_id, token):
    if not isinstance(token, str) or not re.fullmatch(r"[\w-]{43}", token, re.ASCII):
        raise core.APIError(403, "invalid_invitation")
    row = db.execute("""
        SELECT i.family_id FROM family_invite i JOIN member m ON m.id = i.inviter_id
        WHERE i.digest = ? AND i.recipient_id = ? AND i.expires_at > ?
          AND m.family_id = i.family_id AND m.revoked_at IS NULL
          AND m.role = 'parent' AND m.adult = 1 AND m.adult_verified_until > ?
    """, (_hash(token), registration_id, core.now(), core.now())).fetchone()
    if not row:
        raise core.APIError(403, "invalid_invitation")
    db.execute("DELETE FROM family_invite WHERE digest = ?", (_hash(token),))
    return row["family_id"]


def _login(db, body, audience):
    nonce = body.get("nonce")
    token = body.get("identityToken")
    intent = body.get("intent", "signIn")
    if intent not in ("signIn", "create", "join"):
        raise core.APIError(400, "invalid_enrollment")
    if not isinstance(token, str) or not 10 < len(token) <= 16384:
        raise core.APIError(400, "invalid_identity")
    if not isinstance(nonce, str) or not re.fullmatch(r"[A-Za-z0-9_-]{43}", nonce):
        raise core.APIError(401, "expired_challenge")
    digest = _hash(nonce)
    if not db.execute("SELECT 1 FROM apple_nonce WHERE digest = ? AND expires_at > ?",
                      (digest, core.now())).fetchone():
        raise core.APIError(401, "expired_challenge")
    subject = verify_apple(token, digest, audience)
    if db.execute("DELETE FROM apple_nonce WHERE digest = ? AND expires_at > ?", (digest, core.now())).rowcount != 1:
        raise core.APIError(401, "expired_challenge")
    row = _registration(db, subject)
    if row["member_id"]:
        member = db.execute("SELECT * FROM member WHERE id = ?", (row["member_id"],)).fetchone()
        if member["revoked_at"] is not None:
            raise core.APIError(403, "membership_ended")
    remaining = (row["verified_until"] or 0) - core.now()
    if remaining <= 0:
        return 202, {"status": "verificationRequired", "registrationId": row["id"]}
    if row["member_id"]:
        if intent == "join":
            raise core.APIError(409, "already_in_family")
        role, family = member["role"], member["family_id"]
    elif intent == "signIn":
        return 202, {"status": "chooseFamily", "registrationId": row["id"]}
    elif intent == "join":
        role, family = "adult", _redeem_invite(db, row["id"], body.get("invitation"))
    else:
        role, family = "parent", None
    credential = core.provision(db, role=role, family=family, member=row["member_id"], region=row["region"],
                                adult=True, ttl=min(3600, remaining), adult_verification_ttl=remaining)
    if not row["member_id"]:
        db.execute("UPDATE apple_registration SET member_id = ? WHERE id = ?", (credential["memberId"], row["id"]))
        db.execute("DELETE FROM family_invite WHERE recipient_id = ?", (row["id"],))
    return 200, {**credential, "status": "connected"}


def public(db, method, path, body):
    if method != "POST" or path not in {"/sessions/nonce", "/sessions/apple"}:
        return None
    audience = _audience()
    return _challenge(db) if path == "/sessions/nonce" else _login(db, body, audience)


def handle(db, actor, method, path, body):
    if method != "POST":
        return None
    match = re.fullmatch(r"/families/([^/]+)/invites", path)
    if not match:
        return None
    family = core._parent(actor)
    if match.group(1) != family:
        raise core.APIError(404, "not_found")
    registration = body.get("registrationId")
    if not isinstance(registration, str) or len(registration) != 36:
        raise core.APIError(400, "invalid_registration")
    row = db.execute("SELECT member_id FROM apple_registration WHERE id = ?", (registration,)).fetchone()
    if row is None or row["member_id"] is not None:
        raise core.APIError(404, "registration_unavailable")
    invitation = secrets.token_urlsafe(32)
    expiry = core.now() + _INVITE_TTL
    db.execute("DELETE FROM family_invite WHERE expires_at <= ? OR recipient_id = ?", (core.now(), registration))
    db.execute("INSERT INTO family_invite VALUES (?, ?, ?, ?, ?)",
               (_hash(invitation), family, actor["member"], registration, expiry))
    return 201, {"invitation": invitation, "expiresAt": expiry}


def record_adult_check(db, registration_id, region, ttl):
    """A local operator attests an independent check of this specific applicant."""
    if not 1 <= ttl <= core.MAX_SESSION_SECONDS:
        raise ValueError("Verification duration must be between 1 second and 24 hours")
    region = core._region(region)
    row = db.execute("SELECT * FROM apple_registration WHERE id = ?", (registration_id,)).fetchone()
    if row is None:
        raise ValueError("Registration not found")
    if row["member_id"]:
        m = db.execute("SELECT revoked_at, region FROM member WHERE id = ?", (row["member_id"],)).fetchone()
        if m["revoked_at"] is not None or m["region"] != region:
            raise ValueError("Membership ended or verification region differs")
    deadline = core.now() + ttl
    db.execute("UPDATE apple_registration SET verified_until = ?, region = ? WHERE id = ?", (deadline, region, registration_id))
    if row["member_id"]:
        db.execute("UPDATE member SET adult_verified_until = ? WHERE id = ?", (deadline, row["member_id"]))


def main():
    parser = argparse.ArgumentParser(description="Record an independently completed adult and account-ownership check.")
    parser.add_argument("--db", required=True)
    parser.add_argument("--registration", required=True)
    parser.add_argument("--region", required=True)
    parser.add_argument("--verified-seconds", type=int, default=3600)
    parser.add_argument("--adult-and-account-ownership-verified", required=True, action="store_true")
    args = parser.parse_args()
    db = core.connect(args.db)
    try:
        with db:
            record_adult_check(db, args.registration, args.region, args.verified_seconds)
    finally:
        db.close()
    print("Verification recorded. The applicant must complete Sign in with Apple again.")


if __name__ == "__main__":
    main()
