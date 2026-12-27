"""Family consent, private voices, and approved book audio."""

import base64
import binascii
import io
import json
import math
import re
import secrets
import wave
from contextlib import ExitStack, contextmanager

from . import read_along_entitlements
from .core import APIError, check_version
from .provider import ProviderError, configured_voice_provider, get_provider, quality_check
from .voice_store import (
    CHALLENGE_SECONDS, CONSENT_SECONDS, MAX_TOTAL_ATTEMPTS, MAX_UPLOAD_BYTES,
    LEASE_SECONDS, MAX_ATTEMPTS, MODE, PREVIEW_TEXT, SAMPLE_SECONDS, STATEMENT, STATEMENT_VERSION, audit, check_consent,
    create_job, deletion_queued, digest, find_job, install, invalidate_versions,
    member_actor, now, one, read_media, revision, revoke_cast_grant, revoke_consent, revoke_member,
    invalidate_edition, reconcile_media_files, remove_object, stable_digest, store_media, uid,
)

CAST_CACHE_PREFIX = "cast-v1:"
COSYVOICE = "cosyvoice"
OFFLINE_SECONDS = 7 * 24 * 60 * 60
MAX_BOOK_AUDIO_BYTES = 96 * 1024 * 1024
PROVIDER_LEASE_SECONDS = 240
ENROLLMENT_SETTLE_SECONDS = 300
PROVIDER_CONFIGURATION_ERRORS = {"cosyvoice_credentials", "cosyvoice_dependency", "provider_disabled"}


AB_TEXT = ("月亮升起来了，轻轻照着窗边的小树。小兔把叶子放在桌上，听见风吹过窗台。"
           "它拉好被角，闭上眼睛。晚安，小树。晚安，月亮。明天再一起散步吧。")
AB_PREVIEW = AB_TEXT + "咦，窗外下雨了。你猜，小蜗牛会把伞借给谁呢？"
AB_RELATIONS = {"father", "mother", "grandfather", "grandmother", "other"}
AB_RETENTION_SECONDS = 30 * 60


def enrollment_provider():
    return COSYVOICE if configured_voice_provider() == COSYVOICE else MODE


def disclose_provider(body, recorded_provider):
    explicit_mode = body.get("providerMode", MODE)
    if enrollment_provider() != recorded_provider or explicit_mode != recorded_provider:
        raise APIError(409, "voice_provider_mode_changed")


def require_adult(actor, roles=("parent", "adult")):
    if actor["role"] not in roles or not actor["adult"]:
        raise APIError(403, "adult_verification_required")


def authenticated_session(actor):
    if not actor.get("session_id"):
        raise APIError(401, "authentication_required")
    return actor["session_id"]


def session_challenge(db, actor, challenge_id):
    row = one(db, """SELECT * FROM voice_challenge WHERE id=? AND family_id=? AND member_id=?
                    AND session_id=? AND consumed_at IS NULL AND expires_at>?""",
              (challenge_id, actor["family"], actor["member"], authenticated_session(actor), now()))
    if row is None:
        raise APIError(409, "challenge_inactive")
    return row


def upload_bytes(value):
    if not isinstance(value, str) or len(value) > 4 * ((MAX_UPLOAD_BYTES + 2) // 3):
        raise APIError(413, "invalid_upload_size")
    try:
        data = base64.b64decode(value, validate=True)
    except (ValueError, binascii.Error) as error:
        raise APIError(422, "invalid_wav") from error
    if not data or len(data) > MAX_UPLOAD_BYTES:
        raise APIError(413, "invalid_upload_size")
    return data


def upload(db, actor, body):
    require_adult(actor)
    purpose = body.get("purpose")
    if purpose not in ("sample", "statement", "challenge"):
        raise APIError(422, "invalid_upload_purpose")
    challenge_id = body.get("challengeId")
    if purpose != "sample":
        challenge = session_challenge(db, actor, challenge_id)
        expiry = challenge["expires_at"]
    else:
        challenge_id = None
        expiry = now() + SAMPLE_SECONDS
    data = upload_bytes(body.get("audioBase64"))
    try:
        duration = quality_check(data, min_seconds=10 if purpose == "sample" else 1, max_seconds=60)
    except ProviderError as error:
        raise APIError(422, error.code) from error
    asset_id = store_media(db, actor, purpose, data, round(duration * 1000),
                           challenge_id=challenge_id, expires_at=expiry)
    return 201, {"assetId": asset_id, "durationMs": round(duration * 1000), "mode": enrollment_provider()}


def reserved_retakes(db, family, member):
    # The candidate is the reservation. No second ledger to release on failure or revocation.
    return one(db, """SELECT COUNT(*) AS total FROM voice_retake t
        JOIN voice_revision r ON r.id=t.candidate JOIN voice v ON v.id=r.voice_id
        JOIN voice_consent c ON c.id=r.consent_id WHERE v.family_id=? AND v.owner_member_id=?
        AND r.state IN ('cloning','preview_ready') AND c.revoked_at IS NULL AND c.expires_at>?""",
        (family, member, now()))["total"]


def replacement_target(db, actor, voice_id):
    if not isinstance(voice_id, str) or not re.fullmatch(r"[a-f0-9-]{36}", voice_id):
        raise APIError(422, "invalid_voice_comparison")
    old = revision(db, "v.id", voice_id)
    visible_voice(db, actor, old, owner_only=True)
    check_consent(old)
    if old["state"] not in {"preview_ready", "active", "inactive"}:
        raise APIError(409, "voice_state_conflict")
    if not read_along_entitlements.active(db, actor["family"]) and not read_along_entitlements.retakes_remaining(
            db, actor["family"], actor["member"]):
        raise APIError(403, "retake_limit")
    pending = one(db, """SELECT 1 FROM voice_retake t JOIN voice_revision r ON r.id=t.candidate
        JOIN voice_consent c ON c.id=r.consent_id WHERE t.original=? AND c.revoked_at IS NULL
        AND c.expires_at>? AND r.state IN ('cloning','preview_ready')""", (voice_id, now()))
    is_candidate = one(db, "SELECT 1 FROM voice_retake WHERE candidate=?", (old["id"],))
    if pending or (is_candidate and old["state"] == "preview_ready"):
        raise APIError(409, "voice_retake_pending")
    if not read_along_entitlements.active(db, actor["family"]):
        remaining = read_along_entitlements.retakes_remaining(db, actor["family"], actor["member"])
        if reserved_retakes(db, actor["family"], actor["member"]) >= remaining:
            raise APIError(409, "voice_retake_pending")
    return old


def create_challenge(db, actor, body=None):
    require_adult(actor)
    original = (body or {}).get("replaceVoiceId")
    if original is None:
        read_along_entitlements.require_voice_slot(db, actor["family"])
    else:
        replacement_target(db, actor, original)
    challenge_id = uid()
    digits = " ".join(str(secrets.randbelow(10)) for _ in range(4))
    phrase = f"请重复读出四个数字：{digits}"
    expiry = now() + CHALLENGE_SECONDS
    provider = enrollment_provider()
    db.execute("""INSERT INTO voice_challenge (id,family_id,member_id,session_id,phrase,expires_at,provider_name)
                  VALUES (?,?,?,?,?,?,?)""",
               (challenge_id, actor["family"], actor["member"], authenticated_session(actor), phrase, expiry, provider))
    return 201, {"challengeId": challenge_id, "phrase": phrase, "statement": STATEMENT,
                 "statementVersion": STATEMENT_VERSION, "expiresAt": expiry, "mode": provider, "comparisonText": AB_TEXT}


def claimable_asset(db, actor, asset_id, kind, challenge_id=None):
    row = one(db, """SELECT * FROM voice_media WHERE id=? AND family_id=? AND owner_member_id=?
                    AND kind=? AND challenge_id IS ? AND deleted_at IS NULL AND claimed_at IS NULL
                    AND expires_at>?""",
              (asset_id, actor["family"], actor["member"], kind, challenge_id, now()))
    if row is None:
        raise APIError(404, "not_found")
    return row


def create_consent(db, actor, body):
    require_adult(actor)
    if body.get("selfConfirmed") is not True or body.get("statementVersion") != STATEMENT_VERSION:
        raise APIError(422, "consent_confirmation_required")
    challenge = session_challenge(db, actor, body.get("challengeId"))
    disclose_provider(body, challenge["provider_name"])
    segment = claimable_asset(db, actor, body.get("challengeAssetId"), "challenge", challenge["id"])
    statement = claimable_asset(db, actor, body.get("statementAssetId"), "statement", challenge["id"])
    consent_id = uid()
    timestamp = now()
    expires_at = timestamp + CONSENT_SECONDS
    db.execute("""
        INSERT INTO voice_consent
        (id,family_id,subject_member_id,challenge_id,challenge_asset_id,statement_asset_id,
         statement_version,statement_hash,confirmed_at,expires_at) VALUES (?,?,?,?,?,?,?,?,?,?)""",
        (consent_id, actor["family"], actor["member"], challenge["id"], segment["id"],
         statement["id"], STATEMENT_VERSION, digest(STATEMENT), timestamp, expires_at))
    db.execute("UPDATE voice_challenge SET consumed_at=? WHERE id=?", (timestamp, challenge["id"]))
    db.execute("UPDATE voice_media SET expires_at=?,claimed_at=? WHERE id IN (?,?)",
               (expires_at, timestamp, segment["id"], statement["id"]))
    audit(db, actor, "consent_created", consent_id)
    return 201, {"consentId": consent_id, "expiresAt": expires_at, "mode": challenge["provider_name"]}


def owner_consent(db, actor, consent_id):
    consent = one(db, "SELECT * FROM voice_consent WHERE id=? AND family_id=? AND subject_member_id=?",
                  (consent_id, actor["family"], actor["member"]))
    if consent is None:
        raise APIError(404, "not_found")
    return consent


def consent_status(row):
    if row["revoked_at"] is not None:
        return "revoked"
    return "expired" if row["expires_at"] <= now() else "verified"


def create_voice(db, actor, body):
    require_adult(actor)
    if body.get("selfConfirmed") is not True:
        raise APIError(422, "sample_confirmation_required")
    label = body.get("label")
    if not isinstance(label, str) or not 1 <= len(label.strip()) <= 40:
        raise APIError(422, "invalid_voice_label")
    consent = owner_consent(db, actor, body.get("consentId"))
    check_consent(consent)
    challenge = one(db, "SELECT provider_name FROM voice_challenge WHERE id=?", (consent["challenge_id"],))
    provider = challenge["provider_name"]
    disclose_provider(body, provider)
    relation = body.get("comparisonRelation")
    original = body.get("replaceVoiceId")
    if relation is not None and (not isinstance(relation, str) or relation not in AB_RELATIONS
                                 or body.get("keepOriginalForComparison") is not True):
        raise APIError(422, "invalid_voice_comparison")
    existing = revision(db, "c.id", consent["id"])
    if existing is not None:
        if existing["source_asset_id"] != body.get("sampleAssetId") or existing["label"] != label.strip():
            raise APIError(409, "consent_already_used")
        saved = one(db, "SELECT relation FROM voice_comparison WHERE revision=?", (existing["id"],))
        retake = one(db, "SELECT original FROM voice_retake WHERE candidate=?", (existing["id"],))
        if relation != (saved["relation"] if saved else None) or original != (retake["original"] if retake else None):
            raise APIError(409, "consent_already_used")
        job = find_job(db, "clone", existing["id"])
        return 202, {"voiceId": existing["voice_id"], "voiceRevisionId": existing["id"],
                     "jobId": job["id"], "mode": existing["provider_name"]}
    if original is None:
        read_along_entitlements.require_voice_slot(db, actor["family"])
    else:
        replacement_target(db, actor, original)
    source = claimable_asset(db, actor, body.get("sampleAssetId"), "sample")
    voice_id, revision_id = uid(), uid()
    db.execute("INSERT INTO voice VALUES (?,?,?,?)",
               (voice_id, actor["family"], actor["member"], label.strip()))
    db.execute("""INSERT INTO voice_revision(id,voice_id,consent_id,source_asset_id,state,provider_name)
                  VALUES (?,?,?,?,'cloning',?)""", (revision_id, voice_id, consent["id"], source["id"], provider))
    if original is not None:
        db.execute("INSERT INTO voice_retake VALUES (?,?)", (revision_id, original))
    if relation is not None:
        db.execute("INSERT INTO voice_comparison(revision,relation) VALUES (?,?)", (revision_id, relation))
    db.execute("UPDATE voice_media SET claimed_at=? WHERE id=?", (now(), source["id"]))
    job_id = create_job(db, actor, "clone", revision_id, 2)
    if provider == COSYVOICE:
        db.execute("UPDATE voice_job SET stage='awaiting_recording_review',due_at=? WHERE id=?",
                   (consent["expires_at"], job_id))
    audit(db, actor, "voice_requested", voice_id)
    return 202, {"voiceId": voice_id, "voiceRevisionId": revision_id, "jobId": job_id, "mode": provider}


def recording_review(db, revision_id, root=None):
    """Read the current review snapshot. Only available through the local operator CLI."""
    row = revision(db, "r.id", revision_id)
    if row is None or row["provider_name"] != COSYVOICE or row["state"] != "cloning":
        raise APIError(409, "recording_not_reviewable")
    check_consent(row)
    require_adult(member_actor(db, row["family_id"], row["owner_member_id"]))
    challenge = one(db, """SELECT h.phrase FROM voice_consent c JOIN voice_challenge h ON h.id=c.challenge_id
                          WHERE c.id=? AND c.statement_version=? AND c.statement_hash=? AND h.provider_name=?""",
                    (row["consent_id"], STATEMENT_VERSION, digest(STATEMENT), COSYVOICE))
    if challenge is None:
        raise APIError(409, "recording_not_reviewable")
    media = {kind: read_media(db, row[field], row["family_id"], root)
             for kind, field in (("sample", "source_asset_id"), ("statement", "statement_asset_id"),
                                 ("challenge", "challenge_asset_id"))}
    binding = stable_digest([row["id"], row["consent_id"], row["epoch"], STATEMENT_VERSION,
                             challenge["phrase"], {kind: digest(data) for kind, data in media.items()}])
    return row, challenge["phrase"], binding, media


def attest_recording(db, revision_id, reviewed_digest, root=None):
    with write_transaction(db):
        row, _, binding, _ = recording_review(db, revision_id, root)
        if not secrets.compare_digest(binding, reviewed_digest):
            raise APIError(409, "recording_review_mismatch")
        job = find_job(db, "clone", revision_id)
        if job["status"] != "queued" or job["stage"] != "awaiting_recording_review":
            raise APIError(409, "recording_not_reviewable")
        db.execute("INSERT INTO voice_recording_attestation VALUES (?,?,?)", (revision_id, binding, now()))
        db.execute("UPDATE voice_job SET stage='queued',due_at=? WHERE id=?", (now(), job["id"]))
        audit(db, {"family": row["family_id"], "member": "local-ops"}, "voice_recordings_verified", revision_id)


def visible_voice(db, actor, row, owner_only=False):
    if row is None or row["family_id"] != actor["family"]:
        raise APIError(404, "not_found")
    if row["owner_member_id"] == actor["member"]:
        return True
    if owner_only or row["state"] != "active":
        raise APIError(404, "not_found")
    require_adult(actor)
    check_consent(row)
    require_adult(member_actor(db, row["family_id"], row["owner_member_id"]))
    return False


def deletion_receipt(db, row):
    job_id = row["deletion_job_id"]
    job = one(db, "SELECT status FROM voice_job WHERE id=?", (job_id,))
    if job is None:
        return None
    confirmed = one(db, """SELECT id,created_at FROM voice_audit WHERE target_id=?
        AND action='provider_model_deleted' ORDER BY rowid DESC LIMIT 1""", (job_id,))
    receipt = {"requestId": job_id, "status": job["status"], "requestedAt": row["revoked_at"],
               "providerConfirmed": confirmed is not None}
    if confirmed:
        receipt.update({"auditId": confirmed["id"], "providerConfirmedAt": confirmed["created_at"]})
    if job["status"] == "succeeded":
        done = one(db, "SELECT MAX(completed_at) AS at FROM voice_deletion_item WHERE job_id=?", (job_id,))
        receipt["deletedAt"] = done["at"]
    return receipt


def voice_json(db, row, owned):
    payload = {"voiceId": row["voice_id"], "voiceRevisionId": row["id"], "label": row["label"],
               "status": row["state"], "owned": owned, "mode": row["provider_name"]}
    comparison = one(db, "SELECT * FROM voice_comparison WHERE revision=?", (row["id"],))
    if comparison:
        payload["relation"] = comparison["relation"]
        if owned and row["state"] == "preview_ready" and row["revoked_at"] is None and row["expires_at"] > now():
            payload["comparisonText"] = AB_TEXT
            if (comparison["original_until"] or 0) > now():
                source = one(db, "SELECT deleted_at FROM voice_media WHERE id=?", (row["source_asset_id"],))
                payload["originalAvailable"] = bool(source and source["deleted_at"] is None)
    if owned:
        if not read_along_entitlements.active(db, row["family_id"]):
            payload["retakesRemaining"] = read_along_entitlements.retakes_remaining(db, row["family_id"], row["owner_member_id"])
            payload["retakesReserved"] = reserved_retakes(db, row["family_id"], row["owner_member_id"])
        original = one(db, "SELECT original FROM voice_retake WHERE candidate=?", (row["id"],))
        if original and row["state"] in ("cloning", "preview_ready"):
            payload["replacesVoiceId"] = original["original"]
            # Expose counts only. A relative may lend a voice without access to private story titles.
            impact = one(db, """SELECT COUNT(*) AS tracks, COUNT(DISTINCT e.version_id) AS books
                FROM voice_edition e JOIN voice_revision r ON r.voice_id=?
                WHERE e.family_id=? AND e.state!='invalidated' AND (e.voice_revision_id=r.id OR EXISTS
                (SELECT 1 FROM voice_edition_cast c WHERE c.edition_id=e.id AND c.voice_revision_id=r.id))""",
                (original["original"], row["family_id"]))
            payload["replacementTracks"] = impact["tracks"]
            payload["replacementBooks"] = impact["books"]
        payload.update({"consentId": row["consent_id"], "previewHeard": bool(row["preview_heard"])})
        source = one(db, "SELECT deleted_at,expires_at FROM voice_media WHERE id=?", (row["source_asset_id"],))
        if source and source["deleted_at"] is None and (source["expires_at"] or 0) > now():
            payload["sourceAssetId"] = row["source_asset_id"]
        job = find_job(db, "clone", row["id"])
        if job:
            payload["jobId"] = job["id"]
        if row["deletion_job_id"]:
            payload["deletionJobId"] = row["deletion_job_id"]
            payload["deletionReceipt"] = deletion_receipt(db, row)
    return payload


def list_voices(db, actor):
    require_adult(actor)
    ids = db.execute("SELECT id FROM voice WHERE family_id=? ORDER BY rowid DESC",
                     (actor["family"],)).fetchall()
    result = []
    for record in ids:
        row = revision(db, "v.id", record["id"])
        try:
            owned = visible_voice(db, actor, row)
        except APIError:
            continue
        result.append(voice_json(db, row, owned))
    return 200, {"voices": result, "mode": enrollment_provider()}


def read_along_voices(db, actor):
    """Return household-visible roles without consent, account or recording metadata."""
    if actor["family"] is None or actor["role"] not in {"parent", "adult", "child"}:
        raise APIError(404, "not_found")
    result = []
    for item in db.execute("SELECT id FROM voice WHERE family_id=?", (actor["family"],)):
        row = revision(db, "v.id", item["id"])
        if not row or row["state"] != "active" or row["revoked_at"] is not None or row["expires_at"] <= now():
            continue
        comparison = one(db, "SELECT relation FROM voice_comparison WHERE revision=?", (row["id"],))
        result.append({"voiceId": item["id"], "relation": comparison["relation"] if comparison else "other"})
    return 200, {"items": result}


def create_audition_share(db, actor, row, body):
    if body.get("confirmed") is not True or row["state"] not in {"active", "preview_ready"}:
        raise APIError(409, "voice_share_confirmation_required")
    if row["provider_name"] == MODE:
        raise APIError(409, "voice_share_fixture")
    read_media(db, row["preview_asset_id"], actor["family"])
    db.execute("DELETE FROM voice_audition_share WHERE expires_at<=?", (now(),))
    db.execute("DELETE FROM voice_audition_share WHERE revision=?", (row["id"],))
    token = secrets.token_urlsafe(32)
    expires = min(row["expires_at"], now() + 15 * 60)
    db.execute("INSERT INTO voice_audition_share VALUES (?,?,?)", (digest(token), row["id"], expires))
    return 201, {"path": "/voice-audition/" + token, "expiresAt": expires}


def shared_audition(db, token):
    link = one(db, "SELECT revision FROM voice_audition_share WHERE token_hash=? AND expires_at>?",
               (digest(token), now()))
    row = revision(db, "r.id", link["revision"]) if link else None
    if not row or row["state"] not in {"active", "preview_ready"} or row["provider_name"] == MODE:
        raise APIError(404, "not_found")
    if row["revoked_at"] is not None or row["expires_at"] <= now():
        raise APIError(404, "not_found")
    try:
        require_adult(member_actor(db, row["family_id"], row["owner_member_id"]))
        return read_media(db, row["preview_asset_id"], row["family_id"])
    except APIError:
        raise APIError(404, "not_found") from None


def voice_action(db, actor, voice_id, method, action, body):
    row = revision(db, "v.id", voice_id)
    owned = visible_voice(db, actor, row, owner_only=action is not None or method == "DELETE")
    if method == "GET" and action is None:
        return 200, voice_json(db, row, owned)
    if method == "DELETE" and action is None:
        consent = owner_consent(db, actor, row["consent_id"])
        job_id = revoke_consent(db, actor, consent, action="voice_deleted")
        return 202, {"jobId": job_id, "status": "deleting", "mode": row["provider_name"]}
    require_adult(actor)
    check_consent(row)
    if action == "share" and method == "POST":
        return create_audition_share(db, actor, row, body)
    if action == "original" and method == "GET" and row["state"] == "preview_ready":
        comparison = one(db, "SELECT * FROM voice_comparison WHERE revision=?", (row["id"],))
        if comparison and (comparison["original_until"] or 0) > now():
            audio = read_media(db, row["source_asset_id"], actor["family"])
            db.execute("UPDATE voice_comparison SET original_requested_at=? WHERE revision=?", (now(), row["id"]))
            return 200, audio
        raise APIError(404, "not_found")
    if action == "preview" and row["state"] in ("preview_ready", "active", "inactive"):
        if method == "GET" and row["preview_requested"]:
            audio = read_media(db, row["preview_asset_id"], actor["family"])
            db.execute("UPDATE voice_revision SET preview_heard=1 WHERE id=?", (row["id"],))
            return 200, audio
        if method == "POST":
            db.execute("UPDATE voice_revision SET preview_requested=1 WHERE id=?", (row["id"],))
            return 200, {"audioUrl": f"/v1/voices/{voice_id}/preview", "mode": row["provider_name"]}
    if method == "POST" and action == "activate":
        if row["state"] not in ("preview_ready", "inactive", "active") or not row["preview_heard"]:
            raise APIError(409, "preview_required")
        if body.get("previewConfirmed") is not True:
            raise APIError(422, "preview_confirmation_required")
        comparison = one(db, "SELECT * FROM voice_comparison WHERE revision=?", (row["id"],))
        if comparison and (comparison["original_until"] or 0) > now() and comparison["original_requested_at"] is None:
            source = one(db, "SELECT deleted_at FROM voice_media WHERE id=?", (row["source_asset_id"],))
            if source and source["deleted_at"] is None:
                raise APIError(409, "original_preview_required")
        read_media(db, row["preview_asset_id"], actor["family"])
        db.execute("UPDATE voice_revision SET state='active',preview_heard=1 WHERE id=?", (row["id"],))
        changed = db.execute("UPDATE voice_comparison SET original_until=NULL WHERE revision=? AND original_until IS NOT NULL",
                             (row["id"],)).rowcount
        if changed:
            deletion_queued(db, actor, row["source_asset_id"], [("media", row["source_asset_id"], None)])
        retake = one(db, "SELECT original FROM voice_retake WHERE candidate=?", (row["id"],))
        if retake and row["state"] == "preview_ready":
            if not read_along_entitlements.active(db, actor["family"]):
                if not read_along_entitlements.retakes_remaining(db, actor["family"], actor["member"]):
                    raise APIError(403, "retake_limit")
                db.execute("INSERT INTO voice_retake_use VALUES (?,?,?)", (row["id"], actor["family"], actor["member"]))
            old = revision(db, "v.id", retake["original"])
            visible_voice(db, actor, old, owner_only=True)
            check_consent(old)
            if old["revoked_at"] is None:
                revoke_consent(db, actor, owner_consent(db, actor, old["consent_id"]), action="voice_replaced")
        audit(db, actor, "voice_activated", voice_id)
        return 200, {"voiceId": voice_id, "status": "active", "mode": row["provider_name"]}
    if method == "POST" and action == "deactivate" and row["state"] in ("active", "inactive"):
        db.execute("UPDATE voice_revision SET state='inactive' WHERE id=?", (row["id"],))
        audit(db, actor, "voice_deactivated", voice_id)
        return 200, {"voiceId": voice_id, "status": "inactive", "mode": row["provider_name"]}
    raise APIError(409, "voice_state_conflict")


def delete_sample(db, actor, asset_id):
    row = one(db, """SELECT * FROM voice_media WHERE id=? AND family_id=? AND owner_member_id=?
                    AND kind='sample'""", (asset_id, actor["family"], actor["member"]))
    if row is None:
        raise APIError(404, "not_found")
    voice_row = one(db, "SELECT * FROM voice_revision WHERE source_asset_id=?", (asset_id,))
    if voice_row and voice_row["state"] in ("cloning", "failed") and voice_row["provider_submitted_at"]:
        consent = owner_consent(db, actor, voice_row["consent_id"])
        job_id = revoke_consent(db, actor, consent, action="source_deleted")
        return 202, {"jobId": job_id, "status": "deleting", "mode": voice_row["provider_name"]}
    if voice_row and voice_row["state"] == "cloning" and not voice_row["speaker_ref"]:
        from .voice_store import cancel_work
        cancel_work(db, "clone", voice_row["id"])
        db.execute("UPDATE voice_revision SET state='failed' WHERE id=?", (voice_row["id"],))
    job_id = deletion_queued(db, actor, asset_id, [("media", asset_id, None)])
    audit(db, actor, "source_deleted", asset_id)
    return 202, {"jobId": job_id, "status": "deleting", "mode": MODE}


def normalized_locale(locale):
    if isinstance(locale, str):
        return {"en": "en-US", "en-us": "en-US", "zh": "zh-CN", "zh-cn": "zh-CN",
                "zh-hans": "zh-CN"}.get(locale.strip().lower())
    return None


def active_revision(db, revision_id, family_id, consent_epoch=None):
    row = revision(db, "r.id", revision_id)
    if row is None or row["family_id"] != family_id:
        raise APIError(404, "not_found")
    check_consent(row)
    require_adult(member_actor(db, family_id, row["owner_member_id"]))
    if row["state"] != "active" or row["speaker_ref"] is None:
        raise APIError(409, "voice_inactive")
    if consent_epoch is not None and row["epoch"] != consent_epoch:
        raise APIError(409, "consent_inactive")
    return row


def _edition_request_cast(db, actor, version_id, body):
    require_adult(actor, ("parent",))
    if one(db, "SELECT 1 FROM voice_blocked_version WHERE version_id=?", (version_id,)):
        raise APIError(409, "edition_invalidated")
    version = check_version(db, actor, version_id, require_approval=True, for_audio=True)
    pages = db.execute(
        "SELECT page_no,text FROM book_page WHERE version_id=? ORDER BY page_no", (version_id,)
    ).fetchall()
    if not pages:
        raise APIError(409, "edition_empty")
    overrides = body.get("pageVoiceRevisionIds", {})
    page_keys = {str(page["page_no"]) for page in pages}
    if not isinstance(overrides, dict) or not overrides.keys() <= page_keys or any(
        not isinstance(value, str) or not 1 <= len(value) <= 128 for value in overrides.values()
    ):
        raise APIError(422, "invalid_page_voice_revisions")
    default = active_revision(db, body.get("voiceRevisionId"), actor["family"])
    selected = {default["id"]: default}
    cast = {}
    for page in pages:
        page_no = page["page_no"]
        revision_id = overrides.get(str(page_no), default["id"])
        if revision_id not in selected:
            selected[revision_id] = active_revision(db, revision_id, actor["family"])
        cast[page_no] = selected[revision_id]
    return version, pages, cast


def _mixed(cast):
    return len({entry["id"] for entry in cast.values()}) > 1


def _grant_args(version, page_no, voice):
    return voice["family_id"], version["id"], page_no, voice["id"], voice["epoch"]


def _find_grant(db, version, page_no, voice):
    return one(db, """SELECT * FROM voice_cast_grant WHERE family_id=? AND version_id=?
                      AND page_no=? AND voice_revision_id=? AND consent_epoch=?""",
               _grant_args(version, page_no, voice))


def _grant_response(grant, version, page, label):
    status = "revoked" if grant["revoked_at"] is not None else (
        "approved" if grant["approved_at"] is not None else "pending"
    )
    return {
        "grantId": grant["id"], "versionId": grant["version_id"], "pageNo": grant["page_no"],
        "voiceRevisionId": grant["voice_revision_id"], "label": label, "status": status,
        "title": version["title"], "text": page["text"],
    }


def request_cast_grants(db, actor, version_id, body):
    version, pages, cast = _edition_request_cast(db, actor, version_id, body)
    items = []
    if _mixed(cast):
        for page in pages:
            page_no = page["page_no"]
            voice = cast[page_no]
            grant = _find_grant(db, version, page_no, voice)
            if grant is None:
                grant_id = uid()
                db.execute("""
                    INSERT INTO voice_cast_grant(id,family_id,version_id,page_no,voice_revision_id,
                        consent_epoch,content_hash,owner_member_id,created_at) VALUES (?,?,?,?,?,?,?,?,?)
                    """, (grant_id, *_grant_args(version, page_no, voice), version["content_hash"],
                          voice["owner_member_id"], now()))
                grant = _find_grant(db, version, page_no, voice)
                audit(db, actor, "cast_grant_requested", grant_id)
            items.append(_grant_response(grant, version, page, voice["label"]))
    return 200, {"items": items, "mode": MODE}


def _owner_grant_context(db, actor, grant):
    version = check_version(db, actor, grant["version_id"], require_approval=True, for_audio=True)
    page = one(db, "SELECT text FROM book_page WHERE version_id=? AND page_no=?",
               (grant["version_id"], grant["page_no"]))
    voice = revision(db, "r.id", grant["voice_revision_id"])
    if page is None or version["content_hash"] != grant["content_hash"] or voice is None:
        raise APIError(404, "not_found")
    return version, page, voice


def list_own_cast_grants(db, actor):
    require_adult(actor)
    grants = db.execute("""
        SELECT * FROM voice_cast_grant WHERE family_id=? AND owner_member_id=?
        ORDER BY (revoked_at IS NOT NULL), (approved_at IS NOT NULL), rowid DESC
        """, (actor["family"], actor["member"])).fetchall()
    items = []
    for grant in grants:
        try:
            version, page, voice = _owner_grant_context(db, actor, grant)
        except APIError:
            continue
        items.append(_grant_response(grant, version, page, voice["label"]))
    return 200, {"items": items, "mode": MODE}


def act_on_cast_grant(db, actor, grant_id, action):
    require_adult(actor)
    grant = one(db, "SELECT * FROM voice_cast_grant WHERE id=? AND family_id=? AND owner_member_id=?",
                (grant_id, actor["family"], actor["member"]))
    if grant is None:
        raise APIError(404, "not_found")
    if action == "revoke":
        revoke_cast_grant(db, actor, grant)
        return 200, {"grantId": grant_id, "status": "revoked"}
    version, page, voice = _owner_grant_context(db, actor, grant)
    active_revision(db, grant["voice_revision_id"], actor["family"], grant["consent_epoch"])
    if grant["revoked_at"] is not None:
        raise APIError(409, "cast_grant_revoked")
    if grant["approved_at"] is None:
        db.execute("UPDATE voice_cast_grant SET approved_at=? WHERE id=?", (now(), grant_id))
        audit(db, actor, "cast_grant_approved", grant_id)
        grant = one(db, "SELECT * FROM voice_cast_grant WHERE id=?", (grant_id,))
    return 200, _grant_response(grant, version, page, voice["label"])


def _require_cast_grant(grant, version_hash, voice):
    if (grant is None or grant["approved_at"] is None or grant["revoked_at"] is not None
            or grant["content_hash"] != version_hash or grant["owner_member_id"] != voice["owner_member_id"]):
        raise APIError(409, "cast_grant_required")
    return grant["id"]


def _authorized_cast(db, edition):
    rows = db.execute("""
        SELECT * FROM voice_edition_cast WHERE edition_id=? ORDER BY page_no
        """, (edition["id"],)).fetchall()
    is_mixed = edition["cache_key"].startswith(CAST_CACHE_PREFIX)
    if not is_mixed and not rows:
        default = active_revision(db, edition["voice_revision_id"], edition["family_id"], edition["consent_epoch"])
        return {None: default}
    if not is_mixed or [row["page_no"] for row in rows] != list(range(1, edition["page_count"] + 1)):
        raise APIError(409, "edition_invalidated")
    validated = {}
    cast = {}
    for row in rows:
        key = (row["voice_revision_id"], row["consent_epoch"])
        if key not in validated:
            validated[key] = active_revision(db, key[0], edition["family_id"], key[1])
        voice = validated[key]
        grant = one(db, """
            SELECT * FROM voice_cast_grant WHERE id=? AND family_id=? AND version_id=?
            AND page_no=? AND voice_revision_id=? AND consent_epoch=?
            """, (row["grant_id"], edition["family_id"], edition["version_id"], row["page_no"], *key))
        _require_cast_grant(grant, edition["content_hash"], voice)
        cast[row["page_no"]] = voice
    return cast


def edition_access(db, actor, edition_id, *, ready=False):
    row = one(db, "SELECT * FROM voice_edition WHERE id=? AND family_id=?", (edition_id, actor["family"]))
    if row is None:
        raise APIError(404, "not_found")
    if one(db, "SELECT 1 FROM voice_blocked_version WHERE version_id=?", (row["version_id"],)):
        raise APIError(409, "edition_invalidated")
    version = check_version(db, actor, row["version_id"], require_approval=True, for_audio=True)
    read_along_entitlements.require_bundled_voice(db, actor["family"], row["version_id"])
    if row["state"] == "invalidated" or version["content_hash"] != row["content_hash"]:
        raise APIError(409, "edition_invalidated")
    cast = _authorized_cast(db, row)
    if ready and row["state"] != "ready":
        raise APIError(409, "edition_not_ready")
    return row, cast


def edition_result(row, job):
    return {"editionId": row["id"], "jobId": job["id"], "status": row["state"], "mode": row["provider_name"]}


def sentence_timed(db, version_id):
    return one(db, "SELECT version_id FROM read_along_timed_version WHERE version_id=?", (version_id,)) is not None


def split_sentences(text):
    return [part.strip() for part in re.findall(r"[^.!?。！？]+[.!?。！？]*|[.!?。！？]+", text) if part.strip()]


def synthesize_timed_page(provider, profile, text, locale, speed, check_access, cached_audio=None, render=None):
    segments = split_sentences(text)
    frames, audio_parts, elapsed, rate = [], [], 0, None
    for index, sentence in enumerate(segments):
        check_access()
        encoded = cached_audio(index, sentence) if cached_audio else None
        if encoded is None:
            synthesize = render or provider.synthesize
            encoded = synthesize(profile, sentence, locale, speed)
        try:
            with wave.open(io.BytesIO(encoded), "rb") as reader:
                detected = reader.getframerate()
                if (reader.getnchannels(), reader.getsampwidth()) != (1, 2) or (rate is not None and detected != rate):
                    raise ProviderError("incompatible_audio_encoding")
                count = reader.getnframes()
                if count < 1 or elapsed + count > detected * 120:
                    raise ProviderError("invalid_sentence_audio")
                rate = detected
                frames.append(elapsed)
                elapsed += count
                audio_parts.append(reader.readframes(count))
        except (wave.Error, EOFError):
            raise ProviderError("invalid_wav") from None
    if not frames:
        raise ProviderError("invalid_sentence_audio")
    output = io.BytesIO()
    with wave.open(output, "wb") as writer:
        writer.setparams((1, 2, rate, 0, "NONE", "not compressed"))
        writer.writeframes(b"".join(audio_parts))
    return output.getvalue(), [start / rate for start in frames]


def reserve_narration(db, family, version, edition, story_id=None):
    if version in read_along_entitlements.TRIAL_VERSIONS:
        read_along_entitlements.reserve_trial(db, family, "bundled", edition)
    elif story_id or one(db, "SELECT 1 FROM read_along_story WHERE family=? AND version=?", (family, version)):
        read_along_entitlements.reserve_trial(db, family, "story", edition)


def enqueue_edition(db, actor, version_id, body, *, story_id=None):
    version, pages, cast = _edition_request_cast(db, actor, version_id, body)
    read_along_entitlements.require_bundled_voice(db, actor["family"], version_id)
    locale = normalized_locale(body.get("locale", version["language"]))
    if locale is None or locale != normalized_locale(version["language"]):
        raise APIError(422, "invalid_audio_locale")
    speed = body.get("speed", 1)
    if isinstance(speed, bool) or not isinstance(speed, (int, float)) or not math.isfinite(speed) or speed not in (0.8, 1, 1.2):
        raise APIError(422, "invalid_audio_speed")
    speed = float(speed)
    page_digests = [(page["page_no"], digest(page["text"])) for page in pages]
    active = next(iter(cast.values()))
    provider = active["provider_name"]
    if any(voice["provider_name"] != provider for voice in cast.values()):
        raise APIError(409, "incompatible_voice_providers")
    mixed = _mixed(cast)
    cache_parts = [actor["family"], version_id, version["content_hash"], page_digests,
                   active["id"], active["epoch"], locale, speed, provider + "-1", "pcm16-wav"]
    if sentence_timed(db, version_id):
        cache_parts.append("sentence-timed-v1")
    bindings = []
    if mixed:
        for page_no, voice in cast.items():
            grant_id = _require_cast_grant(_find_grant(db, version, page_no, voice), version["content_hash"], voice)
            bindings.append((page_no, voice["id"], voice["epoch"], grant_id))
        cache_parts.append(bindings)
    cache_key = (CAST_CACHE_PREFIX if mixed else "") + stable_digest(cache_parts)
    cached = one(db, "SELECT * FROM voice_edition WHERE cache_key=?", (cache_key,))
    if cached is not None:
        edition_access(db, actor, cached["id"])
        job = find_job(db, "edition", cached["id"])
        return (200 if cached["state"] == "ready" else 202), edition_result(cached, job)
    story = one(db, "SELECT id FROM read_along_story WHERE version=? AND family=?",
                (version_id, actor["family"]))
    if story is not None and read_along_entitlements.active(db, actor["family"]):
        read_along_entitlements.charge_audio_redo(db, actor["family"], story["id"], "edition:" + cache_key)
    edition_id = uid()
    reserve_narration(db, actor["family"], version_id, edition_id, story_id)
    db.execute("""
        INSERT INTO voice_edition
        (id,cache_key,family_id,version_id,content_hash,voice_revision_id,consent_epoch,locale,speed,state,page_count,provider_name)
        VALUES (?,?,?,?,?,?,?,?,?,'pending',?,?)""",
        (edition_id, cache_key, actor["family"], version_id, version["content_hash"],
         active["id"], active["epoch"], locale, speed, len(pages), provider),
    )
    db.executemany("INSERT INTO voice_edition_cast VALUES (?,?,?,?,?)",
                   [(edition_id, *binding) for binding in bindings])
    job_id = create_job(db, actor, "edition", edition_id, len(pages))
    audit(db, actor, "edition_requested", edition_id)
    return 202, {"editionId": edition_id, "jobId": job_id, "status": "pending", "mode": provider}


def list_editions(db, actor, version_id):
    check_version(db, actor, version_id)
    if actor["family"] is None:
        raise APIError(404, "not_found")
    rows = db.execute("""
        SELECT id FROM voice_edition
        WHERE family_id=? AND version_id=? AND state='ready'
        ORDER BY rowid DESC
    """, (actor["family"], version_id))
    items = []
    for row in rows:
        try:
            edition, cast = edition_access(db, actor, row["id"], ready=True)
        except APIError:
            continue
        labels = list({voice["id"]: voice["label"] for voice in cast.values()}.values())
        voice_ids = list(dict.fromkeys(voice["voice_id"] for voice in cast.values()))
        job = find_job(db, "edition", row["id"])
        item = {"editionId": row["id"], "label": " · ".join(labels), "voiceIds": voice_ids,
                "createdAt": job["created_at"] if job else None}
        if edition["provider_name"] != MODE or enrollment_provider() != MODE:
            item["mode"] = edition["provider_name"]
        if len(labels) > 1:
            item["castLabels"] = labels
        items.append(item)
    return 200, {"items": items, "mode": enrollment_provider()}


def bundle_record(db, edition_id):
    return one(db, """SELECT b.*,m.size,m.checksum FROM voice_edition_bundle b
                JOIN voice_media m ON m.id=b.asset_id WHERE b.edition_id=? AND m.deleted_at IS NULL""",
               (edition_id,))


def offline_until(db, actor, row, cast):
    grant = one(db, """SELECT l.ends_at FROM book_version v JOIN book b ON b.id=v.book_id
                       JOIN license l ON l.id=b.license_id WHERE v.id=?""", (row["version_id"],))
    # The scoped offline grant is independent of the short-lived API session.
    deadlines = [now() + OFFLINE_SECONDS, *(entry["expires_at"] for entry in cast.values())]
    if grant:
        deadlines.append(grant["ends_at"])
    return min(deadlines)


def manifest(db, actor, edition_id):
    row, cast = edition_access(db, actor, edition_id, ready=True)
    tracks = db.execute("""
        SELECT t.page_no,m.duration_ms,m.size,m.checksum,s.starts
        FROM voice_page_track t JOIN voice_media m ON m.id=t.asset_id
        LEFT JOIN voice_sentence_timing s ON s.edition_id=t.edition_id AND s.page_no=t.page_no
        WHERE t.edition_id=? AND m.deleted_at IS NULL ORDER BY t.page_no""", (edition_id,)).fetchall()
    if len(tracks) != row["page_count"]:
        raise APIError(409, "edition_not_ready")
    payload = {"editionId": edition_id, "versionId": row["version_id"], "mode": row["provider_name"],
                 "pages": [{"pageNo": track["page_no"], "durationMs": track["duration_ms"],
                            "bytes": track["size"], "sha256": track["checksum"],
                            "audioUrl": f"/v1/editions/{edition_id}/pages/{track['page_no']}/audio"}
                           for track in tracks]}
    for item, track in zip(payload["pages"], tracks):
        if track["starts"] is not None:
            item["sentenceStarts"] = json.loads(track["starts"])
    bundle = bundle_record(db, edition_id)
    if bundle:
        frames = json.loads(bundle["page_start_frames"])
        payload["offline"] = {
            "until": offline_until(db, actor, row, cast),
            "bytes": bundle["size"], "sha256": bundle["checksum"],
            "pageStartFrames": frames, "pageStartsMs": [round(value * 1000 / bundle["sample_rate"]) for value in frames],
            "downloadUrl": f"/v1/editions/{edition_id}/download",
        }
    return 200, payload


def edition_download(db, actor, edition_id):
    edition_access(db, actor, edition_id, ready=True)
    bundle = bundle_record(db, edition_id)
    if bundle is None:
        raise APIError(404, "not_found")
    return 200, read_media(db, bundle["asset_id"], actor["family"])


def page_audio(db, actor, edition_id, page_no):
    edition_access(db, actor, edition_id, ready=True)
    track = one(db, "SELECT asset_id FROM voice_page_track WHERE edition_id=? AND page_no=?",
                (edition_id, page_no))
    if track is None:
        raise APIError(404, "not_found")
    return 200, read_media(db, track["asset_id"], actor["family"])


def job_json(db, job):
    payload = {"jobId": job["id"], "kind": job["kind"], "status": job["status"],
               "stage": job["stage"], "completed": job["completed"], "total": job["total"],
               "retryable": bool(job["retryable"] and _job_has_attempts(job)),
               "mode": MODE}
    if job["error"]:
        payload["error"] = job["error"]
    if job["kind"] == "edition":
        payload["editionId"] = job["target_id"]
        row = one(db, "SELECT provider_name FROM voice_edition WHERE id=?", (job["target_id"],))
        if row:
            payload["mode"] = row["provider_name"]
    if job["kind"] == "clone":
        row = revision(db, "r.id", job["target_id"])
        if row is not None:
            payload["voiceId"] = row["voice_id"]
            payload["mode"] = row["provider_name"]
    return payload


def _job_has_attempts(job):
    # Operators must remain able to finish a permanent deletion after fixing a service outage.
    return job["kind"] == "deletion" or job["attempt"] < MAX_TOTAL_ATTEMPTS


def retry_job(db, actor, job, admin=False):
    if job["status"] not in ("failed", "cancelled") or not job["retryable"] or not _job_has_attempts(job):
        raise APIError(409, "job_not_retryable")
    row = None
    if job["kind"] == "edition":
        item = one(db, "SELECT version_id FROM voice_edition WHERE id=?", (job["target_id"],))
        if item:
            reserve_narration(db, job["family_id"], item["version_id"], job["target_id"])
    if job["kind"] == "edition" and one(db, "SELECT 1 FROM read_along_story WHERE audio_job=?", (job["id"],)):
        story = one(db, "SELECT id FROM read_along_story WHERE audio_job=?", (job["id"],))
        read_along_entitlements.require_story_slot(db, job["family_id"], story["id"])
    if not admin:
        if job["kind"] == "edition":
            require_adult(actor, ("parent",))
            edition_access(db, actor, job["target_id"])
        if job["kind"] == "clone":
            require_adult(actor)
            row = revision(db, "r.id", job["target_id"])
            visible_voice(db, actor, row, owner_only=True)
            check_consent(row)
            read_media(db, row["source_asset_id"], actor["family"])
            previous = one(db, "SELECT original FROM voice_retake WHERE candidate=?", (row["id"],))
            if previous:
                replacement_target(db, actor, previous["original"])
            else:
                read_along_entitlements.require_voice_slot(db, actor["family"])
            db.execute("UPDATE voice_revision SET state='cloning' WHERE id=?", (row["id"],))
    stage, due_at = "queued", now()
    if row is not None and row["provider_name"] == COSYVOICE and not one(
        db, "SELECT 1 FROM voice_recording_attestation WHERE revision_id=?", (row["id"],),
    ):
        stage, due_at = "awaiting_recording_review", row["expires_at"]
    db.execute("""
        UPDATE voice_job SET status='queued',stage=?,attempts_in_cycle=0,due_at=?,
        error=NULL,retryable=0,lease_token=NULL,lease_until=NULL WHERE id=?""", (stage, due_at, job["id"]))
    return 202, job_json(db, one(db, "SELECT * FROM voice_job WHERE id=?", (job["id"],)))


def job_action(db, actor, job_id, method, action):
    job = one(db, "SELECT * FROM voice_job WHERE id=? AND family_id=?", (job_id, actor["family"]))
    if job is None or actor["role"] in ("child", "admin_ops"):
        raise APIError(404, "not_found")
    if job["member_id"] != actor["member"] and not (job["kind"] == "edition" and actor["role"] == "parent"):
        raise APIError(404, "not_found")
    if method == "GET" and action is None:
        return 200, job_json(db, job)
    if method == "POST" and action == "retry":
        return retry_job(db, actor, job)
    if method == "POST" and action == "cancel":
        require_adult(actor)
        if job["kind"] == "deletion" or job["status"] not in ("queued", "running", "retry_wait"):
            raise APIError(409, "job_not_cancellable")
        db.execute("""UPDATE voice_job SET status='cancelled',stage='cancelled',error=NULL,
                    retryable=1,lease_token=NULL,lease_until=NULL WHERE id=?""", (job_id,))
        if job["kind"] == "clone":
            db.execute("UPDATE voice_revision SET state='failed' WHERE id=?", (job["target_id"],))
        else:
            db.execute("DELETE FROM narration_trial WHERE edition=? AND spent=0", (job["target_id"],))
            db.execute("UPDATE voice_edition SET state='partial' WHERE id=?", (job["target_id"],))
        return 200, job_json(db, one(db, "SELECT * FROM voice_job WHERE id=?", (job_id,)))
    return None


def admin_action(db, actor, method, parts):
    if actor["role"] != "admin_ops" or not actor["adult"]:
        raise APIError(404, "not_found")
    if method == "GET" and len(parts) == 2:
        sql = "SELECT * FROM voice_job ORDER BY created_at DESC LIMIT 100"
        if parts[1] == "deletions":
            sql = "SELECT * FROM voice_job WHERE kind='deletion' ORDER BY created_at DESC LIMIT 100"
        jobs = []
        for item in db.execute(sql):
            payload = job_json(db, item)
            if item["kind"] == "deletion":
                provider_item = one(db, "SELECT completed_at FROM voice_deletion_item WHERE job_id=? AND kind='provider'",
                                    (item["id"],))
                if provider_item:
                    record = one(db, """SELECT action,created_at FROM voice_audit WHERE target_id=?
                                      AND action IN ('provider_model_deleted','provider_deletion_unconfirmed')
                                      ORDER BY rowid DESC LIMIT 1""", (item["id"],))
                    if record:
                        payload["providerDeletion"] = {"status": record["action"], "at": record["created_at"]}
            jobs.append(payload)
        return 200, {parts[1]: jobs, "mode": enrollment_provider()}
    if method == "POST" and len(parts) == 4 and parts[1] == "deletions" and parts[3] == "retry":
        job = one(db, "SELECT * FROM voice_job WHERE id=? AND kind='deletion'", (parts[2],))
        if job is None:
            raise APIError(404, "not_found")
        return retry_job(db, actor, job, admin=True)
    return None


def handle(db, actor, method, path, body):
    parts = path.split("?", 1)[0].strip("/").split("/")
    if parts[0] == "v1":
        parts = parts[1:]
    if not parts:
        return None
    area = parts[0]
    count = len(parts)
    body = body or {}
    if not isinstance(body, dict):
        raise APIError(400, "invalid_json")
    for field in ("challengeId", "consentId", "challengeAssetId", "statementAssetId", "sampleAssetId", "voiceRevisionId"):
        if field in body and (not isinstance(body[field], str) or len(body[field]) > 128):
            raise APIError(422, "invalid_identifier")
    if area == "uploads" and method == "POST" and count == 1:
        return upload(db, actor, body)
    if area == "assets" and method == "DELETE" and count == 2:
        return delete_sample(db, actor, parts[1])
    if area == "voice-consents":
        if method == "GET" and count == 1:
            require_adult(actor)
            rows = db.execute("""SELECT c.*, r.voice_id FROM voice_consent c
                LEFT JOIN voice_revision r ON r.consent_id=c.id
                WHERE c.family_id=? AND c.subject_member_id=? ORDER BY c.rowid DESC""",
                              (actor["family"], actor["member"]))
            return 200, {"consents": [{"consentId": row["id"], "status": consent_status(row),
                "voiceId": row["voice_id"], "expiresAt": row["expires_at"], "deletionJobId": row["deletion_job_id"]}
                for row in rows], "mode": MODE}
        if method == "POST" and parts[1:] == ["challenges"]:
            return create_challenge(db, actor, body)
        if method == "POST" and count == 1:
            return create_consent(db, actor, body)
        if method == "GET" and count == 2:
            row = owner_consent(db, actor, parts[1])
            return 200, {"consentId": row["id"], "status": consent_status(row), "expiresAt": row["expires_at"],
                         "deletionJobId": row["deletion_job_id"], "mode": MODE}
        if method == "POST" and count == 3 and parts[2] == "revoke":
            job_id = revoke_consent(db, actor, owner_consent(db, actor, parts[1]))
            row = revision(db, "c.id", parts[1])
            return 202, {"jobId": job_id, "status": "deleting", "mode": row["provider_name"] if row else MODE}
    if area == "read-along" and count == 2 and parts[1] == "voices" and method == "GET":
        return read_along_voices(db, actor)
    if area == "voices":
        if method == "POST" and count == 1:
            return create_voice(db, actor, body)
        if method == "GET" and count == 1:
            return list_voices(db, actor)
        if count in (2, 3):
            return voice_action(db, actor, parts[1], method, parts[2] if count == 3 else None, body)
    if area == "cast-grants":
        if method == "GET" and count == 1:
            return list_own_cast_grants(db, actor)
        if method == "POST" and count == 3 and parts[2] in ("approve", "revoke"):
            return act_on_cast_grant(db, actor, parts[1], parts[2])
    if area == "versions" and method == "POST" and count == 3 and parts[2] == "cast-grants":
        return request_cast_grants(db, actor, parts[1], body)
    if area == "versions" and count == 3 and parts[2] == "editions":
        if method == "POST":
            return enqueue_edition(db, actor, parts[1], body)
        if method == "GET":
            return list_editions(db, actor, parts[1])
    if area == "editions" and method == "GET":
        if count == 4 and parts[2] == "goodnight" and parts[3].isascii() and parts[3].isdigit() and len(parts[3]) <= 4:
            edition, cast = edition_access(db, actor, parts[1], ready=True)
            page = int(parts[3])
            if not 1 <= page <= edition["page_count"]:
                raise APIError(404, "not_found")
            narrator = cast.get(page) or cast.get(None)
            clip = one(db, "SELECT asset FROM voice_goodnight WHERE revision=?", (narrator["id"],))
            if not clip:
                raise APIError(404, "not_found")
            return 200, read_media(db, clip["asset"], actor["family"])
        if count == 3 and parts[2] == "manifest":
            return manifest(db, actor, parts[1])
        if count == 3 and parts[2] == "download":
            return edition_download(db, actor, parts[1])
        if count == 5 and parts[2] == "pages" and parts[4] == "audio":
            if not parts[3].isascii() or not parts[3].isdigit() or len(parts[3]) > 6:
                raise APIError(404, "not_found")
            return page_audio(db, actor, parts[1], int(parts[3]))
    if area == "jobs" and count in (2, 3):
        return job_action(db, actor, parts[1], method, parts[2] if count == 3 else None)
    if area == "admin" and count > 1 and parts[1] in ("jobs", "deletions"):
        return admin_action(db, actor, method, parts)
    return None


class LostLease(Exception):
    """Another worker, cancellation, or revocation superseded this attempt."""


@contextmanager
def write_transaction(db):
    db.execute("BEGIN IMMEDIATE")
    try:
        yield
        db.commit()
    except BaseException:
        db.rollback()
        raise


def _expire_resources(db):
    timestamp = now()
    for consent in db.execute(
        "SELECT * FROM voice_consent WHERE revoked_at IS NULL AND expires_at<=? LIMIT 32", (timestamp,)
    ).fetchall():
        actor = {"family": consent["family_id"], "member": consent["subject_member_id"]}
        revoke_consent(db, actor, consent, action="consent_expired")
    for asset in db.execute(
        "SELECT * FROM voice_media WHERE expires_at<=? AND deleted_at IS NULL LIMIT 64", (timestamp,)
    ).fetchall():
        actor = {"family": asset["family_id"], "member": asset["owner_member_id"]}
        deletion_queued(db, actor, asset["id"], [("media", asset["id"], None)])


def _claim(db, root=None):
    timestamp = now()
    with write_transaction(db):
        _expire_resources(db)
        reconcile_media_files(db, root)
        # An executor that dies before writing its outcome must also consume
        # the bounded retry allowance. Fencing its token prevents late writes.
        expired = db.execute("""SELECT * FROM voice_job WHERE status='running'
            AND lease_until<=? AND attempts_in_cycle>=?""", (timestamp, MAX_ATTEMPTS)).fetchall()
        for row in expired:
            _record_failure(db, row, ProviderError("worker_lease_expired", retryable=True))
        job = one(db, """SELECT * FROM voice_job
            WHERE (status IN ('queued','retry_wait') AND due_at<=?)
               OR (status='running' AND lease_until<=?)
            ORDER BY (kind='deletion') DESC, due_at, rowid LIMIT 1""", (timestamp, timestamp))
        if job is None:
            return None
        lease = uid()
        db.execute("""UPDATE voice_job SET status='running',stage='running',lease_token=?,lease_until=?,
            attempt=attempt+1,attempts_in_cycle=attempts_in_cycle+1 WHERE id=?""",
                   (lease, timestamp + LEASE_SECONDS, job["id"]))
        return one(db, "SELECT * FROM voice_job WHERE id=?", (job["id"],))


def _owned(db, job):
    row = one(db, """SELECT * FROM voice_job WHERE id=? AND status='running'
               AND lease_token=? AND lease_until>?""", (job["id"], job["lease_token"], now()))
    if row is None:
        raise LostLease()
    db.execute("UPDATE voice_job SET lease_until=? WHERE id=?", (now() + LEASE_SECONDS, row["id"]))
    return row


def _extend_provider_lease(db, job, name):
    if name == COSYVOICE:
        db.execute("UPDATE voice_job SET lease_until=? WHERE id=?", (now() + PROVIDER_LEASE_SECONDS, job["id"]))


def _finish(db, job):
    db.execute("""UPDATE voice_job SET status='succeeded',stage='succeeded',completed=total,error=NULL,
                  retryable=0,lease_token=NULL,lease_until=NULL WHERE id=?""", (job["id"],))


def _clone_inputs(db, job):
    _owned(db, job)
    actor = member_actor(db, job["family_id"], job["member_id"])
    require_adult(actor)
    row = revision(db, "r.id", job["target_id"])
    visible_voice(db, actor, row, owner_only=True)
    check_consent(row)
    if row["state"] != "cloning":
        raise APIError(409, "voice_state_conflict")
    return actor, row


def _provider_for(provider, name):
    if provider is not None and provider.name == name:
        return provider
    return get_provider(name=name)


def _reserve_enrollment(db, job):
    with write_transaction(db):
        _, row = _clone_inputs(db, job)
        if row["provider_submitted_at"] is not None:
            raise LostLease()
        db.execute("UPDATE voice_revision SET provider_submitted_at=? WHERE id=?", (now(), row["id"]))
        _extend_provider_lease(db, job, row["provider_name"])


def mark_provider_missing(db, revision_id):
    row = revision(db, "r.id", revision_id)
    if not row or row["provider_name"] != COSYVOICE or row["revoked_at"] is not None:
        return
    if row["state"] not in {"active", "inactive", "preview_ready", "cloning"}:
        return
    actor = {"family": row["family_id"], "member": row["owner_member_id"]}
    db.execute("UPDATE voice_revision SET state='needs_recording' WHERE id=?", (revision_id,))
    editions = db.execute("""SELECT * FROM voice_edition WHERE voice_revision_id=? OR id IN (
        SELECT edition_id FROM voice_edition_cast WHERE voice_revision_id=?)""", (revision_id, revision_id)).fetchall()
    for edition in editions:
        invalidate_edition(db, edition, actor)
    audit(db, actor, "provider_voice_missing", revision_id)


def synthesize_with_tracking(db, provider, row, profile, text, locale, speed=1.0):
    if row["provider_name"] != COSYVOICE:
        return provider.synthesize(profile, text, locale, speed)
    try:
        sound = provider.synthesize(profile, text, locale, speed)
    except ProviderError as error:
        if error.code == "cosyvoice_voice_missing":
            with write_transaction(db):
                mark_provider_missing(db, row["id"])
        raise
    with write_transaction(db):
        db.execute("""INSERT INTO voice_provider_activity(revision,last_used) VALUES (?,?)
            ON CONFLICT(revision) DO UPDATE SET last_used=excluded.last_used""", (row["id"], now()))
    return sound


def probe_provider_voices(db, provider=None, limit=20, inactive_days=270):
    engine = _provider_for(provider, COSYVOICE)
    stamp = now()
    targets = db.execute("""SELECT r.id,r.speaker_ref FROM voice_revision r
        JOIN voice_consent c ON c.id=r.consent_id
        LEFT JOIN voice_provider_activity a ON a.revision=r.id
        JOIN voice_job j ON j.kind='clone' AND j.target_id=r.id
        WHERE r.provider_name='cosyvoice' AND r.state IN ('active','inactive','preview_ready')
          AND c.revoked_at IS NULL AND c.expires_at>? AND r.speaker_ref IS NOT NULL
          AND COALESCE(a.last_used,j.created_at)<=? AND COALESCE(a.checked_at,0)<=?
        ORDER BY COALESCE(a.last_used,j.created_at) LIMIT ?""",
        (stamp, stamp - inactive_days*86400, stamp - 7*86400, limit)).fetchall()
    results = {"checked": 0, "missing": 0}
    for target in targets:
        exists = engine.profile_exists(target["speaker_ref"])
        with write_transaction(db):
            if not exists:
                mark_provider_missing(db, target["id"])
                results["missing"] += 1
            db.execute("""INSERT INTO voice_provider_activity(revision,checked_at) VALUES (?,?)
                ON CONFLICT(revision) DO UPDATE SET checked_at=excluded.checked_at""", (target["id"], stamp))
        results["checked"] += 1
    return results


def _clone(db, job, injected, root):
    with write_transaction(db):
        actor, row = _clone_inputs(db, job)
        provider = _provider_for(injected, row["provider_name"])
        _extend_provider_lease(db, job, row["provider_name"])
        profile = row["speaker_ref"]
        verify_recording = row["provider_name"] == COSYVOICE
        if profile is None:
            if verify_recording:
                attestation = one(db, "SELECT * FROM voice_recording_attestation WHERE revision_id=?", (row["id"],))
                _, _, binding, media = recording_review(db, row["id"], root)
                if attestation is None or not secrets.compare_digest(binding, attestation["review_digest"]):
                    raise APIError(409, "recording_attestation_required")
                sample, statement = media["sample"], media["statement"]
                allow_create = row["provider_submitted_at"] is None
            else:
                sample = read_media(db, row["source_asset_id"], actor["family"], root)
                statement = read_media(db, row["statement_asset_id"], actor["family"], root)
                read_media(db, row["challenge_asset_id"], actor["family"], root)
    if profile is None:
        if verify_recording:
            profile = provider.clone(row["voice_id"], row["consent_id"], sample, statement,
                                     verified=True, allow_create=allow_create,
                                     before_submit=lambda: _reserve_enrollment(db, job))
        else:
            profile = provider.clone(row["voice_id"], row["consent_id"], sample, statement)
        with write_transaction(db):
            _clone_inputs(db, job)
            db.execute("UPDATE voice_revision SET speaker_ref=? WHERE id=?", (profile, row["id"]))
            db.execute("UPDATE voice_job SET stage='preview',completed=1 WHERE id=?", (job["id"],))
            _extend_provider_lease(db, job, row["provider_name"])
    comparison = one(db, "SELECT relation FROM voice_comparison WHERE revision=?", (row["id"],))
    audio = synthesize_with_tracking(db, provider, row, profile, AB_PREVIEW if comparison else PREVIEW_TEXT,
                                     "zh-CN" if comparison else "en-US")
    duration = quality_check(audio, min_seconds=0.1, max_seconds=120)
    goodnight = None
    if comparison:
        # The fixed phrase never sends a child's name to the voice provider.
        try:
            clip = synthesize_with_tracking(db, provider, row, profile, "晚安，做个好梦。", "zh-CN")
            goodnight = (clip, round(quality_check(clip, min_seconds=0.1, max_seconds=10) * 1000))
        except (APIError, ProviderError):
            # An optional clip cannot block enrollment. Device narration covers the missing clip.
            goodnight = None
    with write_transaction(db):
        _clone_inputs(db, job)
        asset = store_media(db, actor, "preview", audio, round(duration * 1000), root=root)
        db.execute("UPDATE voice_revision SET preview_asset_id=?,state='preview_ready' WHERE id=?",
                   (asset, row["id"]))
        if goodnight:
            clip, milliseconds = goodnight
            asset = store_media(db, actor, "goodnight", clip, milliseconds, root=root)
            db.execute("INSERT INTO voice_goodnight(revision,asset) VALUES (?,?)", (row["id"], asset))
        if comparison:
            db.execute("UPDATE voice_comparison SET original_until=? WHERE revision=?",
                       (min(row["expires_at"], now() + AB_RETENTION_SECONDS), row["id"]))
            db.execute("UPDATE voice_media SET expires_at=? WHERE id=?",
                       (min(row["expires_at"], now() + AB_RETENTION_SECONDS), row["source_asset_id"]))
        else:
            deletion_queued(db, actor, row["source_asset_id"], [("media", row["source_asset_id"], None)])
        _finish(db, job)


def _edition_inputs(db, job):
    _owned(db, job)
    actor = member_actor(db, job["family_id"], job["member_id"])
    require_adult(actor, ("parent",))
    edition, cast = edition_access(db, actor, job["target_id"])
    return actor, edition, cast


def _assemble_book(db, actor, tracks, root):
    frames, sample_rate, frame_count = [], None, 0
    output = io.BytesIO()
    try:
        with ExitStack() as audio_file:
            for track in tracks:
                audio = read_media(db, track["asset_id"], actor["family"], root)
                with wave.open(io.BytesIO(audio), "rb") as reader:
                    rate = reader.getframerate()
                    if sample_rate is None:
                        sample_rate = rate
                        writer = audio_file.enter_context(wave.open(output, "wb"))
                        writer.setparams((1, 2, rate, 0, "NONE", "not compressed"))
                    if rate != sample_rate or (reader.getnchannels(), reader.getsampwidth()) != (1, 2):
                        raise ProviderError("incompatible_audio_encoding")
                    frames.append(frame_count)
                    frame_count += reader.getnframes()
                    if 44 + 2 * frame_count > MAX_BOOK_AUDIO_BYTES:
                        raise ProviderError("book_audio_too_large")
                    writer.writeframesraw(reader.readframes(reader.getnframes()))
    except (wave.Error, EOFError):
        raise ProviderError("invalid_wav") from None
    return output.getvalue(), sample_rate, frame_count, frames


def _edition(db, job, injected, root):
    while True:
        with write_transaction(db):
            actor, edition, cast = _edition_inputs(db, job)
            page = one(db, """SELECT p.page_no,p.text FROM book_page p
                WHERE p.version_id=? AND NOT EXISTS (SELECT 1 FROM voice_page_track t
                WHERE t.edition_id=? AND t.page_no=p.page_no) ORDER BY p.page_no LIMIT 1""",
                       (edition["version_id"], edition["id"]))
            if page is None:
                tracks = db.execute("""SELECT t.asset_id FROM voice_page_track t JOIN voice_media m ON t.asset_id=m.id
                    WHERE t.edition_id=? AND m.deleted_at IS NULL ORDER BY t.page_no""", (edition["id"],)).fetchall()
                if not tracks or len(tracks) != edition["page_count"]:
                    raise APIError(409, "edition_incomplete")
                db.execute("UPDATE voice_job SET stage='assembling' WHERE id=?", (job["id"],))
            else:
                voice = cast.get(page["page_no"], cast.get(None))
                if voice is None or voice["provider_name"] != edition["provider_name"]:
                    raise APIError(409, "edition_invalidated")
                db.execute("UPDATE voice_edition SET state='rendering' WHERE id=?", (edition["id"],))
                db.execute("UPDATE voice_job SET stage='rendering' WHERE id=?", (job["id"],))
                _extend_provider_lease(db, job, edition["provider_name"])

        if page is None:
            audio, rate, frame_count, frames = _assemble_book(db, actor, tracks, root)
            with write_transaction(db):
                _edition_inputs(db, job)
                asset = store_media(db, actor, "book", audio, round(1000 * frame_count / rate), root=root)
                db.execute("INSERT INTO voice_edition_bundle VALUES (?,?,?,?)", (edition["id"], asset, rate, json.dumps(frames)))
                db.execute("UPDATE voice_edition SET state='ready' WHERE id=?", (edition["id"],))
                db.execute("UPDATE narration_trial SET spent=1 WHERE edition=?", (edition["id"],))
                _finish(db, job)
            return

        # Revocation, cancellation and other readers remain available during synthesis.
        provider = _provider_for(injected, voice["provider_name"])
        starts = None
        if sentence_timed(db, edition["version_id"]):
            def check_access():
                with write_transaction(db):
                    _edition_inputs(db, job)
                    _extend_provider_lease(db, job, edition["provider_name"])
            def cached_audio(index, sentence):
                if edition["speed"] != 1:
                    return None
                with write_transaction(db):
                    _edition_inputs(db, job)
                    cached = one(db, """SELECT r.asset FROM read_along_revoice r
                        JOIN read_along_story s ON s.id=r.story JOIN voice_media m ON m.id=r.asset
                        WHERE s.version=? AND r.family=? AND r.page=? AND r.segment=? AND r.text=?
                        AND r.revision=? AND r.epoch=? AND r.state='succeeded'
                        AND m.deleted_at IS NULL AND m.expires_at>?
                        ORDER BY r.rowid DESC LIMIT 1""", (edition["version_id"], actor["family"],
                        page["page_no"], index, sentence, voice["id"], voice["epoch"], now()))
                    if cached:
                        return read_media(db, cached["asset"], actor["family"], root)
                return None

            audio, starts = synthesize_timed_page(provider, voice["speaker_ref"], page["text"],
                                                  edition["locale"], edition["speed"], check_access, cached_audio,
                                                  lambda profile, text, locale, speed: synthesize_with_tracking(
                                                      db, provider, voice, profile, text, locale, speed))
        else:
            audio = synthesize_with_tracking(db, provider, voice, voice["speaker_ref"], page["text"],
                                             edition["locale"], edition["speed"])
        duration = quality_check(audio, min_seconds=0.1, max_seconds=120)
        with write_transaction(db):
            _edition_inputs(db, job)
            asset = store_media(db, actor, "page", audio, round(duration * 1000), root=root)
            db.execute("INSERT INTO voice_page_track VALUES (?,?,?,?)",
                       (edition["id"], page["page_no"], digest(page["text"]), asset))
            if starts is not None:
                db.execute("INSERT INTO voice_sentence_timing VALUES (?,?,?)",
                           (edition["id"], page["page_no"], json.dumps(starts)))
            db.execute("UPDATE voice_job SET completed=completed+1 WHERE id=?", (job["id"],))


def _delete(db, job, injected, root):
    actor = {"family": job["family_id"], "member": job["member_id"]}
    while True:
        with write_transaction(db):
            _owned(db, job)
            item = one(db, """SELECT * FROM voice_deletion_item WHERE job_id=? AND completed_at IS NULL
                       ORDER BY (kind='provider'), rowid LIMIT 1""", (job["id"],))
            if item is None:
                db.execute("""UPDATE voice_revision SET speaker_ref=NULL,state='deleted'
                    WHERE consent_id IN (SELECT id FROM voice_consent WHERE deletion_job_id=?)""", (job["id"],))
                _finish(db, job)
                return
            row = revision(db, "c.id", item["linked_id"]) if item["kind"] == "provider" else None
            if row is not None and row["provider_name"] == COSYVOICE:
                not_before = (row["provider_submitted_at"] or 0) + ENROLLMENT_SETTLE_SECONDS
                if row["speaker_ref"] is None and not_before > now():
                    db.execute("""UPDATE voice_job SET status='queued',stage='awaiting_provider_enrollment',
                                  due_at=?,lease_until=NULL,lease_token=NULL,attempt=attempt-1,
                                  attempts_in_cycle=attempts_in_cycle-1 WHERE id=?""", (not_before, job["id"]))
                    return
            db.execute("UPDATE voice_deletion_item SET attempts=attempts+1 WHERE job_id=? AND kind=? AND target=?",
                       (job["id"], item["kind"], item["target"]))
            db.execute("UPDATE voice_job SET stage=? WHERE id=?", ("purge_" + item["kind"], job["id"]))
            if row is not None:
                _extend_provider_lease(db, job, row["provider_name"])
        if item["kind"] == "provider":
            if row is None:
                raise ProviderError("provider_revision_missing")
            try:
                provider = _provider_for(injected, row["provider_name"])
                if row["provider_name"] == COSYVOICE:
                    provider.delete(item["target"], item["linked_id"], profile=row["speaker_ref"])
                else:
                    provider.delete(item["target"], item["linked_id"])
            except ProviderError:
                if row["provider_name"] == COSYVOICE:
                    with write_transaction(db):
                        _owned(db, job)
                        audit(db, actor, "provider_deletion_unconfirmed", job["id"])
                raise
        else:
            remove_object(db, item["target"], root)
        with write_transaction(db):
            _owned(db, job)
            if row is not None and row["provider_name"] == COSYVOICE:
                audit(db, actor, "provider_model_deleted", job["id"])
            db.execute("UPDATE voice_deletion_item SET completed_at=? WHERE job_id=? AND kind=? AND target=?",
                       (now(), job["id"], item["kind"], item["target"]))
            db.execute("UPDATE voice_job SET completed=completed+1 WHERE id=?", (job["id"],))


def _record_failure(db, row, error):
    recoverable_config = getattr(error, "code", None) in PROVIDER_CONFIGURATION_ERRORS
    transient = (error.retryable or recoverable_config) and _job_has_attempts(row)
    automatic = transient and row["attempts_in_cycle"] < MAX_ATTEMPTS
    state = "retry_wait" if automatic else "failed"
    delay = min(60, 2 ** min(row["attempts_in_cycle"], 5)) + secrets.randbelow(3)
    db.execute("""UPDATE voice_job SET status=?,stage=?,due_at=?,lease_until=NULL,lease_token=NULL,
               error=?,retryable=? WHERE id=?""", (state, state, now() + delay, error.code, transient, row["id"]))
    if row["kind"] == "clone" and not automatic:
        db.execute("UPDATE voice_revision SET state='failed' WHERE id=? AND state='cloning'", (row["target_id"],))
    if row["kind"] == "edition":
        if not automatic:
            db.execute("DELETE FROM narration_trial WHERE edition=? AND spent=0", (row["target_id"],))
        db.execute("UPDATE voice_edition SET state='partial' WHERE id=? AND state!='invalidated'", (row["target_id"],))



def _fail(db, job, error):
    with write_transaction(db):
        _record_failure(db, _owned(db, job), error)


def worker(db, *, provider=None, media_root=None, max_jobs=1):
    """Run up to max_jobs. Each claim and each page publication is a separate transaction."""
    processed = 0
    for _ in range(max_jobs):
        job = _claim(db, media_root)
        if job is None:
            break
        processed += 1
        try:
            try:
                operation = {"clone": _clone, "edition": _edition, "deletion": _delete}[job["kind"]]
                operation(db, job, provider, media_root)
            except (ProviderError, APIError) as error:
                _fail(db, job, error)
            except OSError:
                _fail(db, job, ProviderError("private_storage_unavailable", retryable=True))
        except LostLease:
            continue
    return processed
