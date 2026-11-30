"""Family consent, private voices, and approved book audio for the fixture demo."""

import base64
import binascii
import math
import secrets
from contextlib import contextmanager

from .core import APIError, check_version
from .provider import FakeProvider, ProviderError, get_provider, quality_check
from .voice_store import (
    CHALLENGE_SECONDS, CONSENT_SECONDS, MAX_TOTAL_ATTEMPTS, MAX_UPLOAD_BYTES,
    LEASE_SECONDS, MAX_ATTEMPTS, MODE, PREVIEW_TEXT, SAMPLE_SECONDS, STATEMENT, STATEMENT_VERSION, audit, check_consent,
    create_job, deletion_queued, digest, find_job, install, invalidate_versions,
    member_actor, now, one, read_media, revision, revoke_consent, revoke_member,
    reconcile_media_files, remove_object, stable_digest, store_media, uid,
)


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
    return 201, {"assetId": asset_id, "durationMs": round(duration * 1000), "mode": MODE}


def create_challenge(db, actor):
    require_adult(actor)
    challenge_id = uid()
    digits = " ".join(str(secrets.randbelow(10)) for _ in range(4))
    phrase = f"请重复读出四个数字：{digits}"
    expiry = now() + CHALLENGE_SECONDS
    db.execute("INSERT INTO voice_challenge VALUES (?,?,?,?,?,?,NULL)",
               (challenge_id, actor["family"], actor["member"], authenticated_session(actor), phrase, expiry))
    return 201, {"challengeId": challenge_id, "phrase": phrase, "statement": STATEMENT,
                 "statementVersion": STATEMENT_VERSION, "expiresAt": expiry, "mode": MODE}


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
    return 201, {"consentId": consent_id, "expiresAt": expires_at, "mode": MODE}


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
    existing = revision(db, "c.id", consent["id"])
    if existing is not None:
        if existing["source_asset_id"] != body.get("sampleAssetId") or existing["label"] != label.strip():
            raise APIError(409, "consent_already_used")
        job = find_job(db, "clone", existing["id"])
        return 202, {"voiceId": existing["voice_id"], "voiceRevisionId": existing["id"],
                     "jobId": job["id"], "mode": MODE}
    source = claimable_asset(db, actor, body.get("sampleAssetId"), "sample")
    voice_id, revision_id = uid(), uid()
    db.execute("INSERT INTO voice VALUES (?,?,?,?)",
               (voice_id, actor["family"], actor["member"], label.strip()))
    db.execute(
        "INSERT INTO voice_revision(id,voice_id,consent_id,source_asset_id,state) VALUES (?,?,?,?,'cloning')",
        (revision_id, voice_id, consent["id"], source["id"]),
    )
    db.execute("UPDATE voice_media SET claimed_at=? WHERE id=?", (now(), source["id"]))
    job_id = create_job(db, actor, "clone", revision_id, 2)
    audit(db, actor, "voice_requested", voice_id)
    return 202, {"voiceId": voice_id, "voiceRevisionId": revision_id, "jobId": job_id, "mode": MODE}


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


def voice_json(db, row, owned):
    payload = {"voiceId": row["voice_id"], "voiceRevisionId": row["id"], "label": row["label"],
               "status": row["state"], "owned": owned, "mode": MODE}
    if owned:
        payload.update({"consentId": row["consent_id"], "previewHeard": bool(row["preview_heard"])})
        source = one(db, "SELECT deleted_at,expires_at FROM voice_media WHERE id=?", (row["source_asset_id"],))
        if source and source["deleted_at"] is None and (source["expires_at"] or 0) > now():
            payload["sourceAssetId"] = row["source_asset_id"]
        job = find_job(db, "clone", row["id"])
        if job:
            payload["jobId"] = job["id"]
        if row["deletion_job_id"]:
            payload["deletionJobId"] = row["deletion_job_id"]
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
    return 200, {"voices": result, "mode": MODE}


def voice_action(db, actor, voice_id, method, action, body):
    row = revision(db, "v.id", voice_id)
    owned = visible_voice(db, actor, row, owner_only=action is not None or method == "DELETE")
    if method == "GET" and action is None:
        return 200, voice_json(db, row, owned)
    if method == "DELETE" and action is None:
        consent = owner_consent(db, actor, row["consent_id"])
        job_id = revoke_consent(db, actor, consent, action="voice_deleted")
        return 202, {"jobId": job_id, "status": "deleting", "mode": MODE}
    require_adult(actor)
    check_consent(row)
    if action == "preview" and row["state"] in ("preview_ready", "active", "inactive"):
        if method == "GET" and row["preview_requested"]:
            audio = read_media(db, row["preview_asset_id"], actor["family"])
            db.execute("UPDATE voice_revision SET preview_heard=1 WHERE id=?", (row["id"],))
            return 200, audio
        if method == "POST":
            db.execute("UPDATE voice_revision SET preview_requested=1 WHERE id=?", (row["id"],))
            return 200, {"audioUrl": f"/v1/voices/{voice_id}/preview", "mode": MODE}
    if method == "POST" and action == "activate":
        if row["state"] not in ("preview_ready", "inactive", "active") or not row["preview_heard"]:
            raise APIError(409, "preview_required")
        if body.get("previewConfirmed") is not True:
            raise APIError(422, "preview_confirmation_required")
        read_media(db, row["preview_asset_id"], actor["family"])
        db.execute("UPDATE voice_revision SET state='active',preview_heard=1 WHERE id=?", (row["id"],))
        audit(db, actor, "voice_activated", voice_id)
        return 200, {"voiceId": voice_id, "status": "active", "mode": MODE}
    if method == "POST" and action == "deactivate" and row["state"] in ("active", "inactive"):
        db.execute("UPDATE voice_revision SET state='inactive' WHERE id=?", (row["id"],))
        audit(db, actor, "voice_deactivated", voice_id)
        return 200, {"voiceId": voice_id, "status": "inactive", "mode": MODE}
    raise APIError(409, "voice_state_conflict")


def delete_sample(db, actor, asset_id):
    row = one(db, """SELECT * FROM voice_media WHERE id=? AND family_id=? AND owner_member_id=?
                    AND kind='sample'""", (asset_id, actor["family"], actor["member"]))
    if row is None:
        raise APIError(404, "not_found")
    voice_row = one(db, "SELECT id,state,speaker_ref FROM voice_revision WHERE source_asset_id=?", (asset_id,))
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


def edition_access(db, actor, edition_id, *, ready=False):
    row = one(db, "SELECT * FROM voice_edition WHERE id=? AND family_id=?", (edition_id, actor["family"]))
    if row is None:
        raise APIError(404, "not_found")
    if one(db, "SELECT 1 FROM voice_blocked_version WHERE version_id=?", (row["version_id"],)):
        raise APIError(409, "edition_invalidated")
    version = check_version(db, actor, row["version_id"], require_approval=True, for_audio=True)
    if row["state"] == "invalidated" or version["content_hash"] != row["content_hash"]:
        raise APIError(409, "edition_invalidated")
    active = active_revision(db, row["voice_revision_id"], row["family_id"], row["consent_epoch"])
    if ready and row["state"] != "ready":
        raise APIError(409, "edition_not_ready")
    return row, active


def edition_result(row, job):
    return {"editionId": row["id"], "jobId": job["id"], "status": row["state"], "mode": MODE}


def enqueue_edition(db, actor, version_id, body):
    require_adult(actor, ("parent",))
    if one(db, "SELECT 1 FROM voice_blocked_version WHERE version_id=?", (version_id,)):
        raise APIError(409, "edition_invalidated")
    version = check_version(db, actor, version_id, require_approval=True, for_audio=True)
    active = active_revision(db, body.get("voiceRevisionId"), actor["family"])
    locale = normalized_locale(body.get("locale", version["language"]))
    if locale is None or locale != normalized_locale(version["language"]):
        raise APIError(422, "invalid_audio_locale")
    speed = body.get("speed", 1)
    if isinstance(speed, bool) or not isinstance(speed, (int, float)) or not math.isfinite(speed) or speed not in (0.8, 1, 1.2):
        raise APIError(422, "invalid_audio_speed")
    speed = float(speed)
    pages = db.execute(
        "SELECT page_no,text FROM book_page WHERE version_id=? ORDER BY page_no", (version_id,)
    ).fetchall()
    if not pages:
        raise APIError(409, "edition_empty")
    page_digests = [(page["page_no"], digest(page["text"])) for page in pages]
    cache_key = stable_digest([actor["family"], version_id, version["content_hash"], page_digests,
                               active["id"], active["epoch"], locale, speed, "fixture-1", "pcm16-wav"])
    cached = one(db, "SELECT * FROM voice_edition WHERE cache_key=?", (cache_key,))
    if cached is not None:
        edition_access(db, actor, cached["id"])
        job = find_job(db, "edition", cached["id"])
        return (200 if cached["state"] == "ready" else 202), edition_result(cached, job)
    edition_id = uid()
    db.execute("""
        INSERT INTO voice_edition
        (id,cache_key,family_id,version_id,content_hash,voice_revision_id,consent_epoch,locale,speed,state,page_count)
        VALUES (?,?,?,?,?,?,?,?,?,'pending',?)""",
        (edition_id, cache_key, actor["family"], version_id, version["content_hash"],
         active["id"], active["epoch"], locale, speed, len(pages)),
    )
    job_id = create_job(db, actor, "edition", edition_id, len(pages))
    audit(db, actor, "edition_requested", edition_id)
    return 202, {"editionId": edition_id, "jobId": job_id, "status": "pending", "mode": MODE}


def manifest(db, actor, edition_id):
    row, _ = edition_access(db, actor, edition_id, ready=True)
    tracks = db.execute("""
        SELECT t.page_no,m.duration_ms FROM voice_page_track t JOIN voice_media m ON m.id=t.asset_id
        WHERE t.edition_id=? AND m.deleted_at IS NULL ORDER BY t.page_no""", (edition_id,)).fetchall()
    if len(tracks) != row["page_count"]:
        raise APIError(409, "edition_not_ready")
    return 200, {"editionId": edition_id, "versionId": row["version_id"], "mode": MODE,
                 "pages": [{"pageNo": track["page_no"], "durationMs": track["duration_ms"],
                            "audioUrl": f"/v1/editions/{edition_id}/pages/{track['page_no']}/audio"}
                           for track in tracks]}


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
               "retryable": bool(job["retryable"] and job["attempt"] < MAX_TOTAL_ATTEMPTS),
               "mode": MODE}
    if job["error"]:
        payload["error"] = job["error"]
    if job["kind"] == "edition":
        payload["editionId"] = job["target_id"]
    if job["kind"] == "clone":
        row = revision(db, "r.id", job["target_id"])
        if row is not None:
            payload["voiceId"] = row["voice_id"]
    return payload


def retry_job(db, actor, job, admin=False):
    if job["status"] not in ("failed", "cancelled") or not job["retryable"] or job["attempt"] >= MAX_TOTAL_ATTEMPTS:
        raise APIError(409, "job_not_retryable")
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
            db.execute("UPDATE voice_revision SET state='cloning' WHERE id=?", (row["id"],))
    db.execute("""
        UPDATE voice_job SET status='queued',stage='queued',attempts_in_cycle=0,due_at=?,
        error=NULL,retryable=0,lease_token=NULL,lease_until=NULL WHERE id=?""", (now(), job["id"]))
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
        jobs = [job_json(db, item) for item in db.execute(sql)]
        return 200, {parts[1]: jobs, "mode": MODE}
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
            return create_challenge(db, actor)
        if method == "POST" and count == 1:
            return create_consent(db, actor, body)
        if method == "GET" and count == 2:
            row = owner_consent(db, actor, parts[1])
            return 200, {"consentId": row["id"], "status": consent_status(row), "expiresAt": row["expires_at"],
                         "deletionJobId": row["deletion_job_id"], "mode": MODE}
        if method == "POST" and count == 3 and parts[2] == "revoke":
            job_id = revoke_consent(db, actor, owner_consent(db, actor, parts[1]))
            return 202, {"jobId": job_id, "status": "deleting", "mode": MODE}
    if area == "voices":
        if method == "POST" and count == 1:
            return create_voice(db, actor, body)
        if method == "GET" and count == 1:
            return list_voices(db, actor)
        if count in (2, 3):
            return voice_action(db, actor, parts[1], method, parts[2] if count == 3 else None, body)
    if area == "versions" and method == "POST" and count == 3 and parts[2] == "editions":
        return enqueue_edition(db, actor, parts[1], body)
    if area == "editions" and method == "GET":
        if count == 3 and parts[2] == "manifest":
            return manifest(db, actor, parts[1])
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


def _clone(db, job, provider, root):
    with write_transaction(db):
        actor, row = _clone_inputs(db, job)
        profile = row["speaker_ref"]
        if profile is None:
            sample = read_media(db, row["source_asset_id"], actor["family"], root)
            statement = read_media(db, row["statement_asset_id"], actor["family"], root)
            read_media(db, row["challenge_asset_id"], actor["family"], root)
    if profile is None:
        profile = provider.clone(row["voice_id"], row["consent_id"], sample, statement)
        with write_transaction(db):
            _clone_inputs(db, job)
            db.execute("UPDATE voice_revision SET speaker_ref=? WHERE id=?", (profile, row["id"]))
            db.execute("UPDATE voice_job SET stage='preview',completed=1 WHERE id=?", (job["id"],))
    audio = provider.synthesize(profile, PREVIEW_TEXT, "en-US")
    duration = quality_check(audio, min_seconds=0.1, max_seconds=120)
    with write_transaction(db):
        _clone_inputs(db, job)
        asset = store_media(db, actor, "preview", audio, round(duration * 1000), root=root)
        db.execute("UPDATE voice_revision SET preview_asset_id=?,state='preview_ready' WHERE id=?",
                   (asset, row["id"]))
        deletion_queued(db, actor, row["source_asset_id"], [("media", row["source_asset_id"], None)])
        _finish(db, job)


def _edition_inputs(db, job):
    _owned(db, job)
    actor = member_actor(db, job["family_id"], job["member_id"])
    require_adult(actor, ("parent",))
    edition, active = edition_access(db, actor, job["target_id"])
    return actor, edition, active


def _edition(db, job, provider, root):
    while True:
        with write_transaction(db):
            actor, edition, active = _edition_inputs(db, job)
            page = one(db, """SELECT p.page_no,p.text FROM book_page p
                WHERE p.version_id=? AND NOT EXISTS (SELECT 1 FROM voice_page_track t
                WHERE t.edition_id=? AND t.page_no=p.page_no) ORDER BY p.page_no LIMIT 1""",
                       (edition["version_id"], edition["id"]))
            if page is None:
                count = one(db, """SELECT count(*) n FROM voice_page_track t JOIN voice_media m ON t.asset_id=m.id
                    WHERE t.edition_id=? AND m.deleted_at IS NULL""", (edition["id"],))["n"]
                if not count or count != edition["page_count"]:
                    raise APIError(409, "edition_incomplete")
                db.execute("UPDATE voice_edition SET state='ready' WHERE id=?", (edition["id"],))
                _finish(db, job)
                return
            db.execute("UPDATE voice_edition SET state='rendering' WHERE id=?", (edition["id"],))
            db.execute("UPDATE voice_job SET stage='rendering' WHERE id=?", (job["id"],))

        # Revocation, cancellation and other readers remain available during synthesis.
        audio = provider.synthesize(active["speaker_ref"], page["text"], edition["locale"], edition["speed"])
        duration = quality_check(audio, min_seconds=0.1, max_seconds=120)
        with write_transaction(db):
            _edition_inputs(db, job)
            asset = store_media(db, actor, "page", audio, round(duration * 1000), root=root)
            db.execute("INSERT INTO voice_page_track VALUES (?,?,?,?)",
                       (edition["id"], page["page_no"], digest(page["text"]), asset))
            db.execute("UPDATE voice_job SET completed=completed+1 WHERE id=?", (job["id"],))


def _delete(db, job, provider, root):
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
            db.execute("UPDATE voice_deletion_item SET attempts=attempts+1 WHERE job_id=? AND kind=? AND target=?",
                       (job["id"], item["kind"], item["target"]))
            db.execute("UPDATE voice_job SET stage=? WHERE id=?", ("purge_" + item["kind"], job["id"]))
        if item["kind"] == "provider":
            provider.delete(item["target"], item["linked_id"])
        else:
            remove_object(db, item["target"], root)
        with write_transaction(db):
            _owned(db, job)
            db.execute("UPDATE voice_deletion_item SET completed_at=? WHERE job_id=? AND kind=? AND target=?",
                       (now(), job["id"], item["kind"], item["target"]))
            db.execute("UPDATE voice_job SET completed=completed+1 WHERE id=?", (job["id"],))


def _record_failure(db, row, error):
    transient = error.retryable and row["attempt"] < MAX_TOTAL_ATTEMPTS
    automatic = transient and row["attempts_in_cycle"] < MAX_ATTEMPTS
    state = "retry_wait" if automatic else "failed"
    delay = min(60, 2 ** min(row["attempts_in_cycle"], 5)) + secrets.randbelow(3)
    db.execute("""UPDATE voice_job SET status=?,stage=?,due_at=?,lease_until=NULL,lease_token=NULL,
               error=?,retryable=? WHERE id=?""", (state, state, now() + delay, error.code, transient, row["id"]))
    if row["kind"] == "clone" and not automatic:
        db.execute("UPDATE voice_revision SET state='failed' WHERE id=? AND state='cloning'", (row["target_id"],))
    if row["kind"] == "edition":
        db.execute("UPDATE voice_edition SET state='partial' WHERE id=? AND state!='invalidated'", (row["target_id"],))



def _fail(db, job, error):
    with write_transaction(db):
        _record_failure(db, _owned(db, job), error)


def worker(db, *, provider=None, media_root=None, max_jobs=1):
    """Run up to max_jobs. Each claim and each page publication is a separate transaction."""
    provider = get_provider() if provider is None else provider
    if not isinstance(provider, FakeProvider):
        # The fixture server has no trusted speaker attestation/budget authority.
        raise ProviderError("provider_disabled")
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
