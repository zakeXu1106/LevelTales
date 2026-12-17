"""Server-owned quota and StoreKit grant verification."""
import hashlib
import os
from pathlib import Path

from . import core

PRODUCT = "leveltales.fullaccess"
BUNDLE = "app.leveltales"
TRIAL_BOOK = "8a42dc0e-23af-57af-ad78-8a7570b3fab2"
TRIAL_VERSIONS = {TRIAL_BOOK, "63b8939c-185b-44d5-8c1e-8b8479630001"}  # Old clients share the same one-time grant.
SCHEMA = """
CREATE TABLE IF NOT EXISTS narration_trial (
    family TEXT NOT NULL REFERENCES family(id), kind TEXT NOT NULL,
    edition TEXT UNIQUE NOT NULL, spent INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(family,kind)
);
CREATE TABLE IF NOT EXISTS voice_retake_use (
    candidate TEXT PRIMARY KEY, family TEXT NOT NULL, member TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS read_along_storekit (
    id TEXT PRIMARY KEY, family TEXT NOT NULL REFERENCES family(id),
    signed_at INTEGER NOT NULL, revoked INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS read_along_audio_redo (
    story TEXT NOT NULL REFERENCES read_along_story(id) ON DELETE CASCADE,
    request TEXT NOT NULL, PRIMARY KEY(story,request)
);
"""


def install(db):
    db.executescript(SCHEMA)


def active(db, family):
    return db.execute("SELECT 1 FROM read_along_storekit WHERE family=? AND revoked=0", (family,)).fetchone() is not None


def read_along_enabled(db):
    return os.environ.get("LEVELTALES_READ_ALONG", "0") == "1" or db.execute("""
        SELECT 1 FROM read_along_timed_version
        WHERE version_id LIKE '63b8939c-185b-44d5-8c1e-8b847963%' LIMIT 1
    """).fetchone() is not None


def _limit(key, default, floor):
    try:
        return min(10_000, max(floor, int(os.environ.get(key, default))))
    except ValueError:
        raise core.APIError(503, "quota_configuration_invalid") from None


def snapshot(db, family):
    paid = active(db, family)
    usage = db.execute("""
        SELECT
          COALESCE(SUM(s.state IN ('ready','removed') OR (s.state='audio' AND j.status='succeeded') OR (s.state='system_audio' AND a.state='succeeded')),0) AS spent,
          COALESCE(SUM(s.state IN ('queued_text','writing','review_text','queued_art','drawing','review_art')
           OR (s.state='audio' AND j.status IN ('queued','running','retry_wait')) OR (s.state='system_audio' AND a.state IN ('queued','running'))),0) AS reserved
        FROM read_along_story s LEFT JOIN voice_job j ON j.id=s.audio_job
        LEFT JOIN story_system_job a ON a.story=s.id
        WHERE s.family=?
    """, (family,)).fetchone()
    voices = db.execute("""
        SELECT COUNT(*) FROM voice_revision r JOIN voice v ON r.voice_id=v.id
        JOIN voice_consent c ON r.consent_id=c.id
        WHERE v.family_id=? AND c.revoked_at IS NULL AND c.expires_at>?
          AND r.state NOT IN ('deleting','deleted','needs_recording','failed')
          AND NOT EXISTS (SELECT 1 FROM voice_retake t WHERE t.candidate=r.id AND r.state IN ('cloning','preview_ready'))
    """, (family, core.now())).fetchone()[0]
    trial = db.execute("SELECT spent FROM narration_trial WHERE family=? AND kind='bundled'", (family,)).fetchone()
    return {"trialBook": TRIAL_BOOK, "trialState": ("spent" if trial[0] else "reserved") if trial else "available",
            "paid": paid, "storiesUsed": usage["spent"], "storiesReserved": usage["reserved"], "voicesUsed": voices,
            "storyLimit": _limit("LEVELTALES_PAID_STORIES", 100, 2) if paid else 1,
            "voiceLimit": _limit("LEVELTALES_PAID_VOICES", 8, 2) if paid else 1,
            "bundledVoice": paid}


def require_story_slot(db, family):
    info = snapshot(db, family)
    if info["storiesUsed"] + info["storiesReserved"] >= info["storyLimit"]:
        raise core.APIError(403, "read_along_story_limit")


def charge_audio_redo(db, family, story, request):
    if not active(db, family):
        raise core.APIError(403, "read_along_audio_redo_paid")
    existing = db.execute("SELECT 1 FROM read_along_audio_redo WHERE story=? AND request=?",
                          (story, request)).fetchone()
    if existing:
        raise core.APIError(409, "audio_redo_expired")
    count = db.execute("SELECT COUNT(*) FROM read_along_audio_redo WHERE story=?", (story,)).fetchone()[0]
    if count >= _limit("LEVELTALES_STORY_AUDIO_REDOS", 12, 1):
        raise core.APIError(429, "story_segment_limit")
    db.execute("INSERT INTO read_along_audio_redo VALUES (?,?)", (story, request))


def require_voice_slot(db, family):
    if not read_along_enabled(db):
        return
    info = snapshot(db, family)
    if info["voicesUsed"] >= info["voiceLimit"]:
        raise core.APIError(403, "read_along_voice_limit")


def retakes_remaining(db, family, member):
    count = db.execute("SELECT COUNT(*) FROM voice_retake_use WHERE family=? AND member=?",
                       (family, member)).fetchone()[0]
    return max(0, 2 - count)


def reserve_trial(db, family, kind, edition):
    if active(db, family):
        return
    existing = db.execute("SELECT edition FROM narration_trial WHERE family=? AND kind=?",
                          (family, kind)).fetchone()
    if existing:
        if existing["edition"] != edition:
            raise core.APIError(403, "trial_narration_used")
        return
    db.execute("INSERT INTO narration_trial(family,kind,edition) VALUES (?,?,?)", (family, kind, edition))


def require_bundled_voice(db, family, version):
    if version in TRIAL_VERSIONS:
        return
    bundled = any(item["versionID"] == version for item in core.read_along_books())
    if bundled and not active(db, family):
        raise core.APIError(403, "read_along_bundled_voice_paid")


def _verifier():
    try:
        from appstoreserverlibrary.models.Environment import Environment
        from appstoreserverlibrary.signed_data_verifier import SignedDataVerifier
    except ImportError:
        raise core.APIError(503, "storekit_verifier_unconfigured") from None
    mode = os.environ.get("LEVELTALES_STOREKIT_ENVIRONMENT", "").lower()
    modes = {"production": Environment.PRODUCTION, "sandbox": Environment.SANDBOX}
    if os.environ.get("LEVELTALES_STOREKIT_ALLOW_XCODE") == "1":
        modes["xcode"] = Environment.XCODE
    if mode not in modes:
        raise core.APIError(503, "storekit_verifier_unconfigured")
    try:
        paths = os.environ.get("LEVELTALES_STOREKIT_ROOTS", "").split(os.pathsep)
        roots = [Path(path).read_bytes() for path in paths if path]
        if not roots and mode != "xcode":
            raise ValueError
        apple_id = int(os.environ["LEVELTALES_APPLE_APP_ID"]) if mode == "production" else None
        return SignedDataVerifier(roots, mode == "production", modes[mode], BUNDLE, apple_id)
    except (OSError, ValueError, KeyError):
        raise core.APIError(503, "storekit_verifier_unconfigured") from None


def verify_transaction(signed):
    return _decode(signed, "verify_and_decode_signed_transaction")


def _decode(signed, method):
    if not isinstance(signed, str) or not 1 <= len(signed) <= 32_000:
        raise core.APIError(422, "invalid_storekit_receipt")
    verifier = _verifier()
    from appstoreserverlibrary.signed_data_verifier import VerificationException

    try:
        return getattr(verifier, method)(signed)
    except VerificationException:
        raise core.APIError(422, "invalid_storekit_receipt") from None


def _value(value):
    return getattr(value, "value", value)


def _fields(transaction):
    identifier = transaction.originalTransactionId
    if (transaction.productId != PRODUCT or transaction.bundleId != BUNDLE
            or _value(transaction.type) != "Non-Consumable"
            or _value(transaction.inAppOwnershipType) != "PURCHASED"
            or not isinstance(identifier, str) or not identifier.isascii() or not identifier.isdigit()
            or not isinstance(transaction.signedDate, int)):
        raise core.APIError(422, "invalid_storekit_receipt")
    return hashlib.sha256(identifier.encode()).hexdigest(), transaction.signedDate, transaction.revocationDate is not None


def _apply(db, family, transaction):
    key, signed_at, revoked = _fields(transaction)
    token = transaction.appAccountToken
    current = db.execute("SELECT family FROM read_along_storekit WHERE id=?", (key,)).fetchone()
    if (current and current["family"] != family) or (token and str(token).lower() != family):
        raise core.APIError(409, "storekit_different_family")
    db.execute("""INSERT INTO read_along_storekit VALUES (?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET signed_at=MAX(signed_at,excluded.signed_at),
        revoked=MAX(revoked,excluded.revoked)""", (key, family, signed_at, int(revoked)))


def notification(db, body):
    notice = _decode(body.get("signedPayload"), "verify_and_decode_notification")
    if _value(notice.notificationType) not in {"REFUND", "REVOKE"}:
        return 200, {"received": True}
    if not notice.data:
        raise core.APIError(422, "invalid_storekit_receipt")
    tx = verify_transaction(notice.data.signedTransactionInfo)
    key, signed_at, _ = _fields(tx)
    db.execute("UPDATE read_along_storekit SET revoked=1,signed_at=MAX(signed_at,?) WHERE id=?", (signed_at, key))
    return 200, {"received": True}


def handle(db, actor, method, path, body):
    if path not in {"/read-along/entitlements", "/read-along/storekit"}:
        return None
    family = core._parent(actor)
    if not actor["adult"]:
        raise core.APIError(403, "adult_verification_required")
    if method == "POST" and path.endswith("/storekit"):
        _apply(db, family, verify_transaction(body.get("transaction")))
    elif method != "GET" or not path.endswith("/entitlements"):
        raise core.APIError(404, "not_found")
    return 200, {"familyId": family, **snapshot(db, family)}
