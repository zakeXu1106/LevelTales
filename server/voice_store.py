"""SQLite records and private file storage for the fixture voice service."""

import hashlib
import json
import os
import sqlite3
import tempfile
import time
from contextlib import closing
from pathlib import Path
from uuid import uuid4

from .core import APIError

MODE = "fixture"
STATEMENT_VERSION = "fixture-1"
STATEMENT = "我同意小芽英语在本家庭内使用我的声音生成绘本旁白。我理解我可以随时撤回授权。"
PREVIEW_TEXT = "A tiny seed wakes up in the morning light."
CHALLENGE_SECONDS = 10 * 60
SAMPLE_SECONDS = 24 * 60 * 60
CONSENT_SECONDS = 365 * 24 * 60 * 60
LEASE_SECONDS = 45
MAX_ATTEMPTS = 3
MAX_TOTAL_ATTEMPTS = 6
MAX_UPLOAD_BYTES = 6 * 1024 * 1024

SCHEMA = """
CREATE TABLE IF NOT EXISTS voice_challenge (
    id TEXT PRIMARY KEY, family_id TEXT NOT NULL, member_id TEXT NOT NULL,
    session_id TEXT NOT NULL, phrase TEXT NOT NULL, expires_at INTEGER NOT NULL,
    consumed_at INTEGER
);
CREATE TABLE IF NOT EXISTS voice_media (
    id TEXT PRIMARY KEY, family_id TEXT NOT NULL, owner_member_id TEXT NOT NULL,
    kind TEXT NOT NULL, object_key TEXT NOT NULL UNIQUE, size INTEGER NOT NULL,
    checksum TEXT NOT NULL, duration_ms INTEGER NOT NULL,
    challenge_id TEXT REFERENCES voice_challenge(id), expires_at INTEGER,
    claimed_at INTEGER, deleted_at INTEGER
);
CREATE INDEX IF NOT EXISTS voice_media_expiry ON voice_media(expires_at, deleted_at);
CREATE TABLE IF NOT EXISTS voice_consent (
    id TEXT PRIMARY KEY, family_id TEXT NOT NULL, subject_member_id TEXT NOT NULL,
    challenge_id TEXT NOT NULL UNIQUE REFERENCES voice_challenge(id),
    challenge_asset_id TEXT NOT NULL REFERENCES voice_media(id),
    statement_asset_id TEXT NOT NULL REFERENCES voice_media(id),
    statement_version TEXT NOT NULL, statement_hash TEXT NOT NULL,
    confirmed_at INTEGER NOT NULL, expires_at INTEGER NOT NULL,
    epoch INTEGER NOT NULL DEFAULT 1, revoked_at INTEGER, deletion_job_id TEXT
);
CREATE TABLE IF NOT EXISTS voice (
    id TEXT PRIMARY KEY, family_id TEXT NOT NULL, owner_member_id TEXT NOT NULL,
    label TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS voice_family ON voice(family_id);
CREATE TABLE IF NOT EXISTS voice_revision (
    id TEXT PRIMARY KEY, voice_id TEXT NOT NULL UNIQUE REFERENCES voice(id),
    consent_id TEXT NOT NULL UNIQUE REFERENCES voice_consent(id),
    source_asset_id TEXT NOT NULL UNIQUE REFERENCES voice_media(id),
    state TEXT NOT NULL, speaker_ref TEXT,
    preview_asset_id TEXT REFERENCES voice_media(id),
    preview_requested INTEGER NOT NULL DEFAULT 0,
    preview_heard INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS voice_audition_share (
    token_hash TEXT PRIMARY KEY,
    revision TEXT NOT NULL REFERENCES voice_revision(id),
    expires_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS voice_provider_activity (
    revision TEXT PRIMARY KEY REFERENCES voice_revision(id),
    last_used INTEGER, checked_at INTEGER
);
CREATE TABLE IF NOT EXISTS voice_goodnight (
    revision TEXT PRIMARY KEY REFERENCES voice_revision(id),
    asset TEXT NOT NULL REFERENCES voice_media(id)
);
CREATE TABLE IF NOT EXISTS voice_comparison (
    revision TEXT PRIMARY KEY REFERENCES voice_revision(id), relation TEXT NOT NULL,
    original_until INTEGER, original_requested_at INTEGER
);
CREATE TABLE IF NOT EXISTS voice_retake (
    candidate TEXT PRIMARY KEY REFERENCES voice_revision(id),
    original TEXT NOT NULL REFERENCES voice(id)
);
CREATE TABLE IF NOT EXISTS read_along_revoice (
    id TEXT PRIMARY KEY, story TEXT NOT NULL, family TEXT NOT NULL, member TEXT NOT NULL,
    page INTEGER NOT NULL, segment INTEGER NOT NULL, text TEXT NOT NULL,
    revision TEXT NOT NULL REFERENCES voice_revision(id), epoch INTEGER NOT NULL,
    request TEXT NOT NULL, state TEXT NOT NULL, lease TEXT, due INTEGER,
    asset TEXT REFERENCES voice_media(id), error TEXT, created INTEGER NOT NULL,
    UNIQUE(story,request)
);
CREATE TABLE IF NOT EXISTS voice_edition (
    id TEXT PRIMARY KEY, cache_key TEXT NOT NULL UNIQUE, family_id TEXT NOT NULL,
    version_id TEXT NOT NULL, content_hash TEXT NOT NULL,
    voice_revision_id TEXT NOT NULL REFERENCES voice_revision(id),
    consent_epoch INTEGER NOT NULL, locale TEXT NOT NULL, speed REAL NOT NULL,
    state TEXT NOT NULL, page_count INTEGER NOT NULL, deletion_job_id TEXT
);
CREATE INDEX IF NOT EXISTS voice_editions_version ON voice_edition(version_id);
CREATE INDEX IF NOT EXISTS voice_editions_revision ON voice_edition(voice_revision_id);
CREATE TABLE IF NOT EXISTS voice_cast_grant (
    id TEXT PRIMARY KEY, family_id TEXT NOT NULL, version_id TEXT NOT NULL,
    content_hash TEXT NOT NULL, page_no INTEGER NOT NULL,
    voice_revision_id TEXT NOT NULL REFERENCES voice_revision(id), consent_epoch INTEGER NOT NULL,
    owner_member_id TEXT NOT NULL, created_at INTEGER NOT NULL, approved_at INTEGER, revoked_at INTEGER,
    UNIQUE (family_id, version_id, page_no, voice_revision_id, consent_epoch)
);
CREATE INDEX IF NOT EXISTS voice_cast_grants_owner ON voice_cast_grant(family_id, owner_member_id, created_at);
CREATE TABLE IF NOT EXISTS voice_edition_cast (
    edition_id TEXT NOT NULL REFERENCES voice_edition(id), page_no INTEGER NOT NULL,
    voice_revision_id TEXT NOT NULL REFERENCES voice_revision(id), consent_epoch INTEGER NOT NULL,
    grant_id TEXT NOT NULL REFERENCES voice_cast_grant(id),
    PRIMARY KEY(edition_id, page_no)
);
CREATE INDEX IF NOT EXISTS voice_edition_cast_revision ON voice_edition_cast(voice_revision_id, edition_id);
CREATE INDEX IF NOT EXISTS voice_edition_cast_grant ON voice_edition_cast(grant_id, edition_id);
CREATE TABLE IF NOT EXISTS voice_page_track (
    edition_id TEXT NOT NULL REFERENCES voice_edition(id), page_no INTEGER NOT NULL,
    text_hash TEXT NOT NULL, asset_id TEXT NOT NULL REFERENCES voice_media(id),
    PRIMARY KEY(edition_id, page_no)
);
CREATE TABLE IF NOT EXISTS voice_job (
    id TEXT PRIMARY KEY, family_id TEXT NOT NULL, member_id TEXT NOT NULL,
    kind TEXT NOT NULL, target_id TEXT NOT NULL, status TEXT NOT NULL,
    stage TEXT NOT NULL, completed INTEGER NOT NULL DEFAULT 0, total INTEGER NOT NULL,
    attempt INTEGER NOT NULL DEFAULT 0, attempts_in_cycle INTEGER NOT NULL DEFAULT 0,
    due_at INTEGER NOT NULL, lease_until INTEGER, lease_token TEXT,
    error TEXT, retryable INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL,
    UNIQUE(kind, target_id)
);
CREATE INDEX IF NOT EXISTS voice_job_claim ON voice_job(status, due_at, lease_until);
CREATE TABLE IF NOT EXISTS voice_deletion_item (
    job_id TEXT NOT NULL REFERENCES voice_job(id), kind TEXT NOT NULL,
    target TEXT NOT NULL, linked_id TEXT,
    completed_at INTEGER, attempts INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(job_id, kind, target)
);
CREATE TABLE IF NOT EXISTS voice_audit (
    id TEXT PRIMARY KEY, family_id TEXT NOT NULL, member_id TEXT NOT NULL,
    action TEXT NOT NULL, target_id TEXT NOT NULL, created_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS voice_recording_attestation (
    revision_id TEXT PRIMARY KEY REFERENCES voice_revision(id),
    review_digest TEXT NOT NULL, checked_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS read_along_timed_version (
    version_id TEXT PRIMARY KEY REFERENCES book_version(id)
);
CREATE TABLE IF NOT EXISTS voice_sentence_timing (
    edition_id TEXT NOT NULL REFERENCES voice_edition(id), page_no INTEGER NOT NULL,
    starts TEXT NOT NULL, PRIMARY KEY(edition_id, page_no)
);
CREATE TABLE IF NOT EXISTS voice_edition_bundle (
    edition_id TEXT PRIMARY KEY REFERENCES voice_edition(id),
    asset_id TEXT NOT NULL REFERENCES voice_media(id),
    sample_rate INTEGER NOT NULL, page_start_frames TEXT NOT NULL
);
"""


def _journal_path(db):
    path = db.execute("PRAGMA database_list").fetchone()["file"]
    if not path:
        return None
    return Path(os.environ.get("LEVELTALES_REVOCATIONS_DB", path + ".revocations"))


def _journal(path, create=False):
    if create:
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        descriptor = os.open(path, os.O_RDWR | os.O_CREAT, 0o600)
        os.close(descriptor)
    return sqlite3.connect(path.resolve().as_uri() + "?mode=rw", uri=True, timeout=10)


def _record_tombstone(db, kind, identifier):
    path = _journal_path(db)
    if path is None:
        return
    with closing(_journal(path)) as journal, journal:
        binding = db.execute("SELECT journal_id FROM voice_ledger_binding").fetchone()[0]
        if not journal.execute("SELECT 1 FROM ledger WHERE id=?", (binding,)).fetchone():
            raise RuntimeError("Privacy ledger identity mismatch")
        journal.execute("INSERT OR IGNORE INTO tombstone(kind,target) VALUES (?,?)", (kind, identifier))


def _restore_tombstones(db, path):
    binding = db.execute("SELECT * FROM voice_ledger_binding").fetchone()
    with closing(_journal(path, create=binding is None)) as journal, journal:
        if binding is None:
            journal.execute("CREATE TABLE IF NOT EXISTS ledger(id TEXT PRIMARY KEY)")
            journal.execute("""CREATE TABLE IF NOT EXISTS tombstone(seq INTEGER PRIMARY KEY,kind TEXT NOT NULL,
                               target TEXT NOT NULL, UNIQUE(kind,target))""")
            if journal.execute("SELECT 1 FROM ledger").fetchone():
                raise RuntimeError("Privacy ledger already belongs to a different database")
            journal_id = uid()
            journal.execute("INSERT INTO ledger VALUES (?)", (journal_id,))
            db.execute("INSERT INTO voice_ledger_binding VALUES (?,0)", (journal_id,))
            return
        if not journal.execute("SELECT 1 FROM ledger WHERE id=?", (binding["journal_id"],)).fetchone():
            raise RuntimeError("Incorrect privacy ledger for this database")
        high = journal.execute("SELECT COALESCE(max(seq),0) FROM tombstone").fetchone()[0]
        if high < binding["applied"]:
            raise RuntimeError("Privacy ledger is older than the database")
        for _, kind, target in journal.execute(
            "SELECT * FROM tombstone WHERE seq>? ORDER BY seq", (binding["applied"],)
        ):
            if kind == "consent":
                consent = one(db, "SELECT * FROM voice_consent WHERE id=?", (target,))
                if consent is not None:
                    actor = {"family": consent["family_id"], "member": consent["subject_member_id"]}
                    revoke_consent(db, actor, consent, record=False)
            elif kind == "cast_grant":
                grant = one(db, "SELECT * FROM voice_cast_grant WHERE id=?", (target,))
                if grant is not None:
                    actor = {"family": grant["family_id"], "member": grant["owner_member_id"]}
                    revoke_cast_grant(db, actor, grant, record=False)
            elif kind == "source":
                asset = one(db, "SELECT * FROM voice_media WHERE id=? AND kind='sample'", (target,))
                if asset:
                    actor = {"family": asset["family_id"], "member": asset["owner_member_id"]}
                    deletion_queued(db, actor, target, [("media", target, None)], record=False)
            elif kind == "member":
                member = one(db, "SELECT * FROM member WHERE id=?", (target,))
                if member is not None:
                    db.execute("UPDATE member SET revoked_at=COALESCE(revoked_at,?) WHERE id=?", (now(), target))
                    db.execute("DELETE FROM session WHERE member_id=?", (target,))
                    revoke_member(db, {"family": member["family_id"], "member": target}, record=False)
            elif kind == "account":
                from .identity import restore_account_deletion

                restore_account_deletion(db, target)
            elif kind == "version":
                _block_version(db, target)
        db.execute("UPDATE voice_ledger_binding SET applied=?", (high,))


def install(db):
    db.executescript(SCHEMA)
    db.execute("CREATE TABLE IF NOT EXISTS voice_ledger_binding(journal_id TEXT PRIMARY KEY, applied INTEGER NOT NULL)")
    db.execute("CREATE TABLE IF NOT EXISTS voice_blocked_version(version_id TEXT PRIMARY KEY)")
    db.execute("CREATE TABLE IF NOT EXISTS voice_file_sweep (id INTEGER PRIMARY KEY, checked_at INTEGER NOT NULL)")
    with db:
        db.execute("BEGIN IMMEDIATE")
        columns = {column["name"] for column in db.execute("PRAGMA table_info(voice_challenge)")}
        if "provider_name" not in columns:
            db.execute("ALTER TABLE voice_challenge ADD COLUMN provider_name TEXT NOT NULL DEFAULT 'fixture'")
        columns = {column["name"] for column in db.execute("PRAGMA table_info(voice_revision)")}
        if "provider_name" not in columns:
            db.execute("ALTER TABLE voice_revision ADD COLUMN provider_name TEXT NOT NULL DEFAULT 'fixture'")
        if "provider_submitted_at" not in columns:
            db.execute("ALTER TABLE voice_revision ADD COLUMN provider_submitted_at INTEGER")
        columns = {column["name"] for column in db.execute("PRAGMA table_info(voice_edition)")}
        if "provider_name" not in columns:
            db.execute("ALTER TABLE voice_edition ADD COLUMN provider_name TEXT NOT NULL DEFAULT 'fixture'")
    path = _journal_path(db)
    if path is None:
        db.execute("INSERT INTO voice_ledger_binding SELECT ?,0 WHERE NOT EXISTS(SELECT 1 FROM voice_ledger_binding)", (uid(),))
        db.commit()
    else:
        # A missing original ledger must fail startup before a restored database can serve media.
        db.execute("BEGIN IMMEDIATE")
        try:
            _restore_tombstones(db, path)
            db.commit()
        except BaseException:
            db.rollback()
            raise


def now():
    return int(time.time())


def uid():
    return str(uuid4())


def digest(value):
    if isinstance(value, str):
        value = value.encode("utf-8")
    return hashlib.sha256(value).hexdigest()


def stable_digest(value):
    return digest(json.dumps(value, ensure_ascii=False, separators=(",", ":"), sort_keys=True))


def one(db, statement, args=()):
    return db.execute(statement, args).fetchone()


def media_dir(root=None):
    return Path(root or os.environ.get("LEVELTALES_MEDIA_ROOT", "var/media"))


def _media_prefix(db):
    binding = one(db, "SELECT journal_id FROM voice_ledger_binding")
    return "lt-" + binding["journal_id"] + "-"


def reconcile_media_files(db, root=None):
    # Called with the main database write lock held. An interrupted upload (or a
    # media backup restored independently) can leave files with no live index.
    timestamp = now()
    last = one(db, "SELECT checked_at FROM voice_file_sweep WHERE id=1")
    if last and timestamp - last["checked_at"] < 3600:
        return
    folder = media_dir(root)
    if folder.exists():
        prefix = _media_prefix(db)
        for candidate in folder.glob(prefix + "*"):
            row = one(db, "SELECT deleted_at FROM voice_media WHERE object_key=?", (candidate.name,))
            if row is None or row["deleted_at"] is not None:
                candidate.unlink(missing_ok=True)
    db.execute("INSERT OR REPLACE INTO voice_file_sweep VALUES (1,?)", (timestamp,))


def store_media(db, actor, kind, data, duration_ms, *, challenge_id=None, expires_at=None, root=None):
    asset_id = uid()
    prefix = _media_prefix(db)
    key = f"{prefix}{uuid4().hex}.wav"
    folder = media_dir(root)
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    temp_name = None
    try:
        with tempfile.NamedTemporaryFile(dir=folder, prefix=prefix, suffix=".pending", delete=False) as destination:
            temp_name = destination.name
            destination.write(data)
        os.replace(temp_name, folder / key)
        db.execute(
            """INSERT INTO voice_media
               (id,family_id,owner_member_id,kind,object_key,size,checksum,duration_ms,challenge_id,expires_at)
               VALUES (?,?,?,?,?,?,?,?,?,?)""",
            (asset_id, actor["family"], actor["member"], kind, key, len(data), digest(data),
             duration_ms, challenge_id, expires_at),
        )
    except BaseException:
        if temp_name is not None:
            Path(temp_name).unlink(missing_ok=True)
        (folder / key).unlink(missing_ok=True)
        raise
    return asset_id


def read_media(db, asset_id, family_id, root=None):
    row = one(db, "SELECT * FROM voice_media WHERE id=? AND family_id=?", (asset_id, family_id))
    if row is None or row["deleted_at"] is not None:
        raise APIError(404, "not_found")
    if row["expires_at"] is not None and row["expires_at"] <= now():
        raise APIError(404, "not_found")
    try:
        data = (media_dir(root) / row["object_key"]).read_bytes()
    except FileNotFoundError as error:
        raise APIError(404, "not_found") from error
    if len(data) != row["size"] or digest(data) != row["checksum"]:
        raise APIError(404, "not_found")
    return data


def mark_media_deleted(db, asset_id):
    db.execute("UPDATE voice_media SET deleted_at=COALESCE(deleted_at,?) WHERE id=?", (now(), asset_id))


def member_actor(db, family_id, member_id):
    member = one(
        db, "SELECT * FROM member WHERE id=? AND family_id=? AND revoked_at IS NULL",
        (member_id, family_id),
    )
    if member is None:
        raise APIError(404, "not_found")
    adult = bool(member["adult"] and (member["adult_verified_until"] or 0) > now())
    return {"family": family_id, "member": member_id, "role": member["role"], "adult": adult,
            "region": member["region"]}


def revision(db, field, identifier):
    if field not in ("r.id", "v.id", "c.id"):
        raise ValueError("Unsupported voice lookup")
    return one(
        db,
        f"""SELECT r.*, v.id AS voice_id, v.family_id, v.owner_member_id, v.label,
                   c.challenge_asset_id,c.statement_asset_id,c.expires_at,c.epoch,c.revoked_at,
                   c.deletion_job_id
              FROM voice_revision r JOIN voice v ON v.id=r.voice_id
              JOIN voice_consent c ON c.id=r.consent_id WHERE {field}=?""",
        (identifier,),
    )


def check_consent(consent):
    if consent["revoked_at"] is not None or consent["expires_at"] <= now():
        raise APIError(409, "consent_inactive")


def audit(db, actor, action, target_id):
    db.execute("INSERT INTO voice_audit VALUES (?,?,?,?,?,?)",
               (uid(), actor["family"], actor["member"], action, target_id, now()))


def create_job(db, actor, kind, target, total):
    job_id = uid()
    timestamp = now()
    db.execute(
        """INSERT INTO voice_job
           (id,family_id,member_id,kind,target_id,status,stage,total,due_at,created_at)
           VALUES (?,?,?,?,?,'queued','queued',?,?,?)""",
        (job_id, actor["family"], actor["member"], kind, target, total, timestamp, timestamp),
    )
    return job_id


def find_job(db, kind, target):
    return one(db, "SELECT * FROM voice_job WHERE kind=? AND target_id=?", (kind, target))


def add_deletion_item(db, job_id, kind, target, linked_id=None):
    if not target:
        return
    db.execute(
        "INSERT OR IGNORE INTO voice_deletion_item(job_id,kind,target,linked_id) VALUES (?,?,?,?)",
        (job_id, kind, target, linked_id),
    )
    if kind == "media":
        mark_media_deleted(db, target)


def deletion_queued(db, actor, target, entries, *, record=True):
    if record and one(db, "SELECT 1 FROM voice_media WHERE id=? AND kind='sample'", (target,)):
        _record_tombstone(db, "source", target)
    existing = find_job(db, "deletion", target)
    if existing is not None:
        return existing["id"]
    job_id = create_job(db, actor, "deletion", target, 0)
    for kind, resource, linked in entries:
        add_deletion_item(db, job_id, kind, resource, linked)
    db.execute(
        "UPDATE voice_job SET total=(SELECT count(*) FROM voice_deletion_item WHERE job_id=?) WHERE id=?",
        (job_id, job_id),
    )
    return job_id


def cancel_work(db, kind, target):
    db.execute(
        """UPDATE voice_job SET status='cancelled',stage='cancelled',lease_token=NULL,
           lease_until=NULL,error=NULL,retryable=0 WHERE kind=? AND target_id=?
           AND status IN ('queued','running','retry_wait','failed')""",
        (kind, target),
    )


def edition_assets(db, edition_id):
    return [("media", row["asset_id"], None) for row in db.execute(
        """SELECT asset_id FROM voice_page_track WHERE edition_id=?
           UNION ALL SELECT asset_id FROM voice_edition_bundle WHERE edition_id=?""",
        (edition_id, edition_id)
    )]


def invalidate_edition(db, edition, actor, deletion_job_id=None):
    if edition["state"] == "invalidated":
        return
    entries = edition_assets(db, edition["id"])
    if deletion_job_id is not None:
        for kind, resource, linked in entries:
            add_deletion_item(db, deletion_job_id, kind, resource, linked)
    elif entries:
        deletion_job_id = deletion_queued(db, actor, edition["id"], entries)
    db.execute("UPDATE voice_edition SET state='invalidated',deletion_job_id=? WHERE id=?",
               (deletion_job_id, edition["id"]))
    db.execute("DELETE FROM narration_trial WHERE edition=? AND spent=0", (edition["id"],))
    cancel_work(db, "edition", edition["id"])


def invalidate_versions(db, version_ids, *, record=True):
    if isinstance(version_ids, str):
        version_ids = (version_ids,)
    for version_id in version_ids:
        if record:
            _record_tombstone(db, "version", version_id)
        _block_version(db, version_id)


def _block_version(db, version_id):
    db.execute("INSERT OR IGNORE INTO voice_blocked_version VALUES (?)", (version_id,))
    editions = db.execute("SELECT * FROM voice_edition WHERE version_id=?", (version_id,)).fetchall()
    for edition in editions:
        actor = {"family": edition["family_id"], "member": "system"}
        invalidate_edition(db, edition, actor)


def revoke_cast_grant(db, actor, grant, *, record=True):
    if record:
        _record_tombstone(db, "cast_grant", grant["id"])
    if grant["revoked_at"] is not None:
        return
    db.execute("UPDATE voice_cast_grant SET revoked_at=? WHERE id=?", (now(), grant["id"]))
    editions = db.execute(
        """SELECT e.* FROM voice_edition e JOIN voice_edition_cast c ON c.edition_id=e.id
           WHERE c.grant_id=?""", (grant["id"],),
    ).fetchall()
    for edition in editions:
        invalidate_edition(db, edition, actor)
    audit(db, actor, "cast_grant_revoked", grant["id"])


def revoke_consent(db, actor, consent, action="consent_revoked", *, record=True):
    if record:
        _record_tombstone(db, "consent", consent["id"])
    if consent["revoked_at"] is not None:
        return consent["deletion_job_id"]
    row = revision(db, "c.id", consent["id"])
    db.execute("UPDATE voice_consent SET revoked_at=?,epoch=epoch+1 WHERE id=?",
               (now(), consent["id"]))
    entries = [("media", consent["challenge_asset_id"], None),
               ("media", consent["statement_asset_id"], None)]
    if row is not None:
        db.execute("DELETE FROM voice_recording_attestation WHERE revision_id=?", (row["id"],))
        db.execute("UPDATE voice_revision SET state='deleting' WHERE id=?", (row["id"],))
        db.execute("UPDATE voice_cast_grant SET revoked_at=? WHERE voice_revision_id=? AND revoked_at IS NULL",
                   (now(), row["id"]))
        cancel_work(db, "clone", row["id"])
        segments = db.execute("SELECT asset FROM read_along_revoice WHERE revision=? AND asset IS NOT NULL",
                              (row["id"],)).fetchall()
        entries.extend(("media", segment["asset"], None) for segment in segments)
        db.execute("DELETE FROM read_along_revoice WHERE revision=?", (row["id"],))
        goodnight = one(db, "SELECT asset FROM voice_goodnight WHERE revision=?", (row["id"],))
        if goodnight:
            entries.append(("media", goodnight["asset"], None))
            db.execute("DELETE FROM voice_goodnight WHERE revision=?", (row["id"],))
        entries.extend([("media", row["source_asset_id"], None),
                        ("media", row["preview_asset_id"], None),
                        ("provider", row["voice_id"], consent["id"])])
    job_id = deletion_queued(db, actor, consent["id"], entries)
    if row is not None:
        editions = db.execute(
            """SELECT * FROM voice_edition WHERE voice_revision_id=? OR id IN (
                   SELECT edition_id FROM voice_edition_cast WHERE voice_revision_id=?
               )""", (row["id"], row["id"]),
        ).fetchall()
        for edition in editions:
            invalidate_edition(db, edition, actor, job_id)
    db.execute(
        "UPDATE voice_job SET total=(SELECT count(*) FROM voice_deletion_item WHERE job_id=?) WHERE id=?",
        (job_id, job_id),
    )
    db.execute("UPDATE voice_consent SET deletion_job_id=? WHERE id=?", (job_id, consent["id"]))
    audit(db, actor, action, consent["id"])
    return job_id


def revoke_member(db, actor, *, record=True):
    if record:
        _record_tombstone(db, "member", actor["member"])
    consents = db.execute(
        "SELECT * FROM voice_consent WHERE family_id=? AND subject_member_id=? AND revoked_at IS NULL",
        (actor["family"], actor["member"]),
    ).fetchall()
    for consent in consents:
        revoke_consent(db, actor, consent, action="member_revoked", record=record)
    for row in db.execute(
        "SELECT id FROM voice_media WHERE family_id=? AND owner_member_id=? AND kind IN ('sample','statement','challenge') AND claimed_at IS NULL AND deleted_at IS NULL",
        (actor["family"], actor["member"]),
    ).fetchall():
        deletion_queued(db, actor, row["id"], [("media", row["id"], None)], record=record)


def remove_object(db, asset_id, root=None):
    row = one(db, "SELECT object_key,deleted_at FROM voice_media WHERE id=?", (asset_id,))
    if row is not None and row["deleted_at"] is not None:
        (media_dir(root) / row["object_key"]).unlink(missing_ok=True)
