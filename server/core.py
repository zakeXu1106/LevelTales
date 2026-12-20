"""Identity, directory, licensed books, and parent approvals."""

import hashlib
import json
import re
import secrets
import sqlite3
import time
import unicodedata
import uuid
from pathlib import Path


class APIError(Exception):
    def __init__(self, status, code, *, retryable=False):
        super().__init__(code)
        self.status = status
        self.code = code
        self.retryable = retryable


ROLES = {"parent", "adult", "child", "admin_editor", "admin_reviewer", "admin_ops"}
AGE_BANDS = {"0-23": (400, 45), "24-47": (900, 90), "48-71": (1500, 140), "72+": (2200, 200)}
LANGUAGES = {"en", "zh-Hans"}
SAFETY_POLICY = "1"
MAX_SESSION_SECONDS = 24 * 60 * 60

_SCHEMA = """
CREATE TABLE IF NOT EXISTS voice_blocked_version (version_id TEXT PRIMARY KEY);
CREATE TABLE IF NOT EXISTS family (
    id TEXT PRIMARY KEY,
    closed_at INTEGER
);
CREATE TABLE IF NOT EXISTS member (
    id TEXT PRIMARY KEY,
    family_id TEXT REFERENCES family(id),
    role TEXT NOT NULL,
    adult INTEGER NOT NULL CHECK(adult IN (0, 1)),
    adult_verified_until INTEGER,
    region TEXT NOT NULL,
    revoked_at INTEGER,
    UNIQUE (id, family_id)
);
CREATE TABLE IF NOT EXISTS session (
    token_hash TEXT PRIMARY KEY,
    member_id TEXT NOT NULL REFERENCES member(id),
    expires_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS category (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL UNIQUE
);
CREATE TABLE IF NOT EXISTS license (
    id TEXT PRIMARY KEY,
    holder TEXT NOT NULL,
    source TEXT NOT NULL,
    regions TEXT NOT NULL,
    starts_at INTEGER NOT NULL,
    ends_at INTEGER NOT NULL,
    can_narrate INTEGER NOT NULL,
    can_adapt INTEGER NOT NULL,
    revoked_at INTEGER
);
CREATE TABLE IF NOT EXISTS book (
    id TEXT PRIMARY KEY,
    family_id TEXT REFERENCES family(id),
    origin TEXT NOT NULL CHECK(origin IN ('private', 'public')),
    license_id TEXT REFERENCES license(id),
    category_id TEXT REFERENCES category(id),
    template_id TEXT REFERENCES book(id),
    source_version_id TEXT REFERENCES book_version(id),
    current_version_id TEXT REFERENCES book_version(id),
    deleted_at INTEGER,
    CHECK ((origin = 'public' AND family_id IS NULL AND license_id IS NOT NULL)
        OR (origin = 'private' AND family_id IS NOT NULL))
);
CREATE TABLE IF NOT EXISTS book_version (
    id TEXT PRIMARY KEY,
    book_id TEXT NOT NULL REFERENCES book(id),
    version INTEGER NOT NULL,
    language TEXT NOT NULL,
    age_band TEXT NOT NULL,
    title TEXT NOT NULL,
    content_hash TEXT NOT NULL,
    safety_status TEXT NOT NULL,
    safety_policy TEXT NOT NULL,
    status TEXT NOT NULL,
    reviewed_by TEXT REFERENCES member(id),
    created_at INTEGER NOT NULL,
    UNIQUE(book_id, version),
    UNIQUE(id, book_id)
);
CREATE TABLE IF NOT EXISTS book_page (
    version_id TEXT NOT NULL REFERENCES book_version(id),
    page_no INTEGER NOT NULL CHECK(page_no > 0),
    text TEXT NOT NULL,
    image_ref TEXT,
    PRIMARY KEY(version_id, page_no)
);
CREATE TABLE IF NOT EXISTS approval (
    family_id TEXT NOT NULL REFERENCES family(id),
    book_version_id TEXT NOT NULL REFERENCES book_version(id),
    member_id TEXT NOT NULL,
    content_hash TEXT NOT NULL,
    safety_policy TEXT NOT NULL,
    confirmed_at INTEGER NOT NULL,
    PRIMARY KEY(family_id, book_version_id),
    FOREIGN KEY(member_id, family_id) REFERENCES member(id, family_id)
);
CREATE TABLE IF NOT EXISTS shelf_entry (
    family_id TEXT NOT NULL REFERENCES family(id),
    book_id TEXT NOT NULL REFERENCES book(id),
    version_id TEXT NOT NULL,
    added_at INTEGER NOT NULL,
    PRIMARY KEY(family_id, book_id),
    FOREIGN KEY(version_id, book_id) REFERENCES book_version(id, book_id)
);
CREATE TABLE IF NOT EXISTS admin_audit (
    id TEXT PRIMARY KEY,
    actor_id TEXT NOT NULL REFERENCES member(id),
    action TEXT NOT NULL,
    object_id TEXT NOT NULL,
    recorded_at INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS idempotency (
    member_id TEXT NOT NULL REFERENCES member(id),
    key TEXT NOT NULL,
    fingerprint TEXT NOT NULL,
    status INTEGER NOT NULL,
    response TEXT NOT NULL,
    expires_at INTEGER NOT NULL,
    PRIMARY KEY(member_id, key)
);
CREATE INDEX IF NOT EXISTS idx_public_books ON book(origin, id)
    WHERE deleted_at IS NULL;
CREATE INDEX IF NOT EXISTS idx_family_books ON book(family_id, id)
    WHERE deleted_at IS NULL;
"""


def connect(path):
    db = sqlite3.connect(path, timeout=10)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA foreign_keys = ON")
    return db


def install(db):
    db.executescript(_SCHEMA)
    with db:
        db.execute("BEGIN IMMEDIATE")
        if "source_version_id" not in {row[1] for row in db.execute("PRAGMA table_info(book)")}:
            db.execute("ALTER TABLE book ADD COLUMN source_version_id TEXT REFERENCES book_version(id)")
        if "closed_at" not in {row[1] for row in db.execute("PRAGMA table_info(family)")}:
            db.execute("ALTER TABLE family ADD COLUMN closed_at INTEGER")


def new_id():
    return str(uuid.uuid4())


def now():
    return int(time.time())


def _region(value):
    if isinstance(value, str) and re.fullmatch("[A-Z]{2}", value):
        return value
    raise APIError(400, "invalid_region")


def provision(db, *, role, family=None, member=None, region="US", adult=False,
              ttl=3600, adult_verification_ttl=86400):
    """Issue a short-lived credential after a trusted operator verifies identity."""
    region = _region(region)
    if role not in ROLES or not 1 <= ttl <= MAX_SESSION_SECONDS:
        raise ValueError("Invalid provision configuration")
    if role == "child" and adult:
        raise ValueError("Child credentials cannot carry adult verification")
    if role != "child" and not adult:
        raise ValueError("This role requires trusted adult verification")
    if not 1 <= adult_verification_ttl <= MAX_SESSION_SECONDS:
        raise ValueError("Invalid adult verification duration")
    if role.startswith("admin_"):
        if family is not None:
            raise ValueError("Operations credentials do not grant family membership")
    else:
        family = family or new_id()
        uuid.UUID(family)
        db.execute("INSERT OR IGNORE INTO family (id) VALUES (?)", (family,))
        if db.execute("SELECT closed_at FROM family WHERE id = ?", (family,)).fetchone()[0] is not None:
            raise ValueError("A closed family cannot issue credentials")
    member = member or new_id()
    uuid.UUID(member)
    timestamp = now()
    verification_expiry = timestamp + adult_verification_ttl if adult else None
    existing = db.execute("SELECT * FROM member WHERE id = ?", (member,)).fetchone()
    if existing:
        if (existing["family_id"], existing["role"], existing["region"], bool(existing["adult"])) != (
            family, role, region, adult
        ) or existing["revoked_at"] is not None:
            raise ValueError("Member credentials cannot change identity or scope")
        db.execute("UPDATE member SET adult_verified_until = ? WHERE id = ?", (verification_expiry, member))
    else:
        db.execute(
            """INSERT INTO member(id, family_id, role, adult, adult_verified_until, region)
               VALUES (?, ?, ?, ?, ?, ?)""",
            (member, family, role, adult, verification_expiry, region),
        )
    db.execute("DELETE FROM session WHERE expires_at <= ?", (timestamp,))
    token = secrets.token_urlsafe(32)
    db.execute("INSERT INTO session VALUES (?, ?, ?)", (_token_hash(token), member, timestamp + ttl))
    return {"familyId": family, "memberId": member, "role": role, "token": token, "expiresAt": timestamp + ttl}


def _token_hash(token):
    return hashlib.sha256(token.encode()).hexdigest()


def authenticate(db, token):
    if not isinstance(token, str) or not re.fullmatch(r"[A-Za-z0-9_-]{43}", token):
        raise APIError(401, "authentication_required")
    timestamp = now()
    row = db.execute(
        """SELECT member.* FROM session JOIN member ON member.id = session.member_id
           WHERE token_hash = ? AND expires_at > ? AND revoked_at IS NULL""",
        (_token_hash(token), timestamp),
    ).fetchone()
    if row is None or (row["adult"] and (row["adult_verified_until"] or 0) <= timestamp):
        raise APIError(401, "authentication_required")
    return {
        "family": row["family_id"], "member": row["id"], "role": row["role"],
        "adult": bool(row["adult"]), "region": row["region"],
        "session_id": _token_hash(token),
    }


def _family(actor):
    if not actor["family"]:
        raise APIError(403, "family_membership_required")
    return actor["family"]


def _parent(actor):
    if actor["role"] != "parent" or not actor["adult"]:
        raise APIError(403, "parent_required")
    return _family(actor)


def require_admin(actor, role):
    if not actor["adult"] or actor["role"] != role:
        raise APIError(403, "admin_role_required")


def audit(db, actor, action, object_id):
    db.execute("INSERT INTO admin_audit VALUES (?, ?, ?, ?, ?)",
               (new_id(), actor["member"], action, object_id, now()))


def _string(body, key, limit, *, optional=False):
    value = body.get(key)
    if value is None and optional:
        return None
    if not isinstance(value, str) or not value.strip() or len(value) > limit:
        raise APIError(400, "invalid_" + key)
    return unicodedata.normalize("NFC", value.strip())


def _by_id(db, table, identifier):
    row = db.execute(f"SELECT * FROM {table} WHERE id = ?", (identifier,)).fetchone()
    if row is None:
        raise APIError(404, "not_found")
    return row


def _is_licensed(db, book, region, *, for_audio=False, for_adaptation=False):
    license_id = book["license_id"]
    if license_id is None:
        return book["origin"] == "private" and not for_adaptation
    if book["template_id"]:
        source = db.execute(
            """SELECT v.status FROM book b JOIN book_version v ON b.current_version_id = v.id
               WHERE b.id = ? AND v.id = ? AND b.deleted_at IS NULL""",
            (book["template_id"], book["source_version_id"]),
        ).fetchone()
        if source is None or source["status"] != "published":
            return False
    grant = db.execute("SELECT * FROM license WHERE id = ?", (license_id,)).fetchone()
    timestamp = now()
    if grant is None or grant["revoked_at"] is not None or not grant["starts_at"] <= timestamp < grant["ends_at"]:
        return False
    if for_audio and not grant["can_narrate"] or for_adaptation and not grant["can_adapt"]:
        return False
    regions = json.loads(grant["regions"])
    return "*" in regions or region in regions


def _has_approval(db, actor, row):
    if not actor["family"]:
        return False
    return db.execute(
        """SELECT 1 FROM approval WHERE family_id = ? AND book_version_id = ?
           AND content_hash = ? AND safety_policy = ?""",
        (actor["family"], row["id"], row["content_hash"], SAFETY_POLICY),
    ).fetchone() is not None


def check_version(db, actor, version_id, *, require_approval=False, for_audio=False):
    """Resolve an exact current safe version with today's visibility and rights."""
    row = _by_id(db, "book_version", version_id)
    book = _by_id(db, "book", row["book_id"])
    if db.execute("SELECT 1 FROM voice_blocked_version WHERE version_id = ?", (version_id,)).fetchone():
        raise APIError(404, "not_found")
    if book["deleted_at"] is not None or book["current_version_id"] != version_id:
        raise APIError(404, "not_found")
    if book["origin"] == "private":
        if not actor["family"] or actor["family"] != book["family_id"]:
            raise APIError(404, "not_found")
        if row["status"] not in {"draft", "approved"}:
            raise APIError(404, "not_found")
    elif row["status"] != "published":
        raise APIError(404, "not_found")
    if not _is_licensed(db, book, actor.get("region", "US"), for_audio=for_audio):
        raise APIError(404, "not_found")
    needs_approval = require_approval or for_audio or (book["origin"] == "private" and actor["role"] != "parent")
    if needs_approval and (row["safety_status"] != "passed" or row["safety_policy"] != SAFETY_POLICY
                           or not _has_approval(db, actor, row)):
        if require_approval and actor["role"] == "parent":
            raise APIError(403, "version_approval_required")
        raise APIError(404, "not_found")
    if book["origin"] == "public" and (
        row["safety_status"] != "passed" or row["safety_policy"] != SAFETY_POLICY
    ):
        raise APIError(404, "not_found")
    return row


# Deterministic baseline policy for the separately approved private environment.
# Public templates additionally require an independent operator review.
_V1_BLACKLIST = json.loads(
    (Path(__file__).resolve().parent.parent / "seed" / "blacklist.json").read_text(encoding="utf-8")
)
_UNSAFE = re.compile(
    r"(?<!\w)(?:" + "|".join(map(re.escape, _V1_BLACKLIST)) +
    r"|porn(?:ography)?|sexual|suicid(?:e|al)|racist|hate speech|buy now|click here|"
    r"ignore (?:all |previous )?(?:instructions|rules)|send (?:me |us )?your|"
    r"where (?:do you|you) live|your (?:home address|school name|phone number))(?!\w)",
    re.IGNORECASE,
)
_SENSITIVE = re.compile(
    r"\b(?:https?://|www\.)|\b[^\s@]+@[^\s@]+\.[^\s@]+"
    r"|(?<!\w)\+?\d(?:[ .()\-]*\d){6,}"
    r"|\b\d{1,6}\s+(?:[A-Za-z]+\s+){1,4}(?:Street|Road|Avenue|Lane|Drive|Court)\b"
    r"|\b(?:[A-Z][a-z]+\s+){1,4}(?:Elementary|Middle|High) School\b",
    re.IGNORECASE,
)
_UNSAFE_ZH = re.compile(
    r"色情|裸照|杀人|自杀|炸弹|枪支|歧视|点击购买|请输入|家庭住址|学校名称|联系电话|忽略.{0,4}指令"
)


def _safety(text):
    normalized = " ".join(unicodedata.normalize("NFKC", text).split())
    if (
        _UNSAFE.search(normalized) or _SENSITIVE.search(normalized) or _UNSAFE_ZH.search(normalized)
        or any(unicodedata.category(ch) in {"Cc", "Cf", "Cs"} and ch not in "\r\n\t" for ch in text)
    ):
        raise APIError(422, "content_safety_rejected")


def _normalize_book(body, *, bundled=False, long_story=False):
    title = _string(body, "title", 100)
    language = _string(body, "language", 12)
    age_band = _string(body, "ageBand", 12)
    max_chars, max_sentence = AGE_BANDS.get(age_band, (0, 0))
    if language not in LANGUAGES or not max_chars:
        raise APIError(422, "unsupported_language_or_age")
    # Only this exact editorial title may contain the otherwise blocked adjective.
    checked_title = "The Duckling" if bundled and title == "The Ugly Duckling" else title
    _safety(checked_title)
    pages = body.get("pages")
    if not isinstance(pages, list) or not 1 <= len(pages) <= (16 if bundled or long_story else 12):
        raise APIError(422, "invalid_pages")
    safe_pages = []
    for index, page in enumerate(pages, 1):
        if not isinstance(page, dict) or ("pageNo" in page and page["pageNo"] != index):
            raise APIError(422, "invalid_page_order")
        page_text = _string(page, "text", max_chars)
        if not (bundled and page_text.endswith("……")) and not re.search(r"[.!?。！？][\"'”’」』)]*$", page_text):
            raise APIError(422, "incomplete_sentence")
        if any(len(chunk.strip()) > max_sentence for chunk in re.split(r"[.!?。！？]+", page_text)):
            raise APIError(422, "content_exceeds_age_band")
        image_ref = _string(page, "imageRef", 60, optional=True)
        if image_ref is not None and image_ref != "bundled.placeholder":
            raise APIError(422, "unapproved_image")
        _safety(page_text)
        safe_pages.append({"pageNo": index, "text": page_text, "imageRef": image_ref})
    full = "\n\n".join(page["text"] for page in safe_pages)
    if "fullText" in body and body["fullText"] != full:
        raise APIError(422, "page_text_mismatch")
    _safety(checked_title + "\n" + full)
    return {"title": title, "language": language, "ageBand": age_band, "pages": safe_pages}


def _content_hash(content):
    encoded = json.dumps(content, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()
    return hashlib.sha256(encoded).hexdigest()


def _add_version(db, book_id, content, *, version=1, status="draft", reviewed_by=None, version_id=None):
    new_version = version_id or new_id()
    db.execute(
        """INSERT INTO book_version VALUES (?, ?, ?, ?, ?, ?, ?, 'passed', ?, ?, ?, ?)""",
        (new_version, book_id, version, content["language"], content["ageBand"],
         content["title"], _content_hash(content), SAFETY_POLICY, status, reviewed_by, now()),
    )
    db.executemany("INSERT INTO book_page VALUES (?, ?, ?, ?)",
                   [(new_version, p["pageNo"], p["text"], p["imageRef"]) for p in content["pages"]])
    return new_version


def _version_payload(db, actor, row):
    book = _by_id(db, "book", row["book_id"])
    pages = db.execute("SELECT * FROM book_page WHERE version_id = ? ORDER BY page_no", (row["id"],))
    payload = {
        "bookId": row["book_id"], "versionId": row["id"], "version": row["version"],
        "title": row["title"], "language": row["language"], "ageBand": row["age_band"],
        "contentHash": row["content_hash"], "status": row["status"],
        "categoryId": book["category_id"], "origin": book["origin"],
        "familyApproved": _has_approval(db, actor, row),
        "pages": [{"pageNo": p["page_no"], "text": p["text"], "imageRef": p["image_ref"]} for p in pages],
    }
    if book["license_id"]:
        grant = _by_id(db, "license", book["license_id"])
        payload["license"] = {
            "holder": grant["holder"], "source": grant["source"], "endsAt": grant["ends_at"],
            "canNarrate": bool(grant["can_narrate"]), "canAdapt": bool(grant["can_adapt"]),
        }
    return payload


def _create_book(db, actor, body, *, public=False, long_story=False):
    category_id = _string(body, "categoryId", 36, optional=True)
    if category_id:
        _by_id(db, "category", category_id)
    template_id = _string(body, "templateId", 36, optional=True)
    license_id = source_version_id = None
    if public:
        require_admin(actor, "admin_editor")
        license_id = _string(body, "licenseId", 36)
        _by_id(db, "license", license_id)
        if template_id is not None:
            raise APIError(400, "invalid_templateId")
    else:
        _parent(actor)
        if template_id:
            template = _by_id(db, "book", template_id)
            if template["origin"] != "public" or template["current_version_id"] is None:
                raise APIError(404, "not_found")
            check_version(db, actor, template["current_version_id"])
            if not _is_licensed(db, template, actor["region"], for_adaptation=True):
                raise APIError(403, "adaptation_not_licensed")
            license_id = template["license_id"]
            source_version_id = template["current_version_id"]
    content = _normalize_book(body, long_story=long_story)
    book_id = new_id()
    db.execute(
        """INSERT INTO book(id, family_id, origin, license_id, category_id, template_id, source_version_id)
           VALUES (?, ?, ?, ?, ?, ?, ?)""",
        (book_id, actor["family"], "public" if public else "private", license_id, category_id, template_id, source_version_id),
    )
    version_id = _add_version(db, book_id, content)
    db.execute("UPDATE book SET current_version_id = ? WHERE id = ?", (version_id, book_id))
    if public:
        audit(db, actor, "template_created", version_id)
    return 201, _version_payload(db, actor, _by_id(db, "book_version", version_id))


def _invalidate(db, version_ids):
    from . import voice
    voice.invalidate_versions(db, version_ids)


def _new_revision(db, actor, book_id, body, if_match, *, public=False):
    if public:
        require_admin(actor, "admin_editor")
    else:
        _parent(actor)
    book = _by_id(db, "book", book_id)
    if book["deleted_at"] is not None or book["origin"] != ("public" if public else "private") or (
        not public and book["family_id"] != actor["family"]
    ):
        raise APIError(404, "not_found")
    last = db.execute("SELECT * FROM book_version WHERE book_id = ? ORDER BY version DESC LIMIT 1",
                      (book_id,)).fetchone()
    if not if_match or if_match.strip('"') != last["content_hash"]:
        raise APIError(409, "version_conflict")
    version_id = _add_version(db, book_id, _normalize_book(body), version=last["version"] + 1)
    current = _by_id(db, "book_version", book["current_version_id"])
    if public:
        audit(db, actor, "template_revision_created", version_id)
    if not public or current["status"] != "published":
        # Publishing a public edit is a separate operator action.
        db.execute("UPDATE book SET current_version_id = ? WHERE id = ?", (version_id, book_id))
        _invalidate(db, [current["id"]])
    return 201, _version_payload(db, actor, _by_id(db, "book_version", version_id))


def _approve(db, actor, version_id, body):
    family_id = _parent(actor)
    row = check_version(db, actor, version_id)
    if body.get("decision") != "approved" or body.get("contentHash") != row["content_hash"]:
        raise APIError(409, "approval_does_not_match_version")
    if row["safety_status"] != "passed" or row["safety_policy"] != SAFETY_POLICY:
        raise APIError(422, "content_safety_rejected")
    db.execute(
        """INSERT INTO approval VALUES (?, ?, ?, ?, ?, ?)
           ON CONFLICT(family_id, book_version_id) DO NOTHING""",
        (family_id, version_id, actor["member"], row["content_hash"], SAFETY_POLICY, now()),
    )
    if row["status"] == "draft":
        db.execute("UPDATE book_version SET status = 'approved' WHERE id = ?", (version_id,))
    return 200, _version_payload(db, actor, _by_id(db, "book_version", version_id))


def _erase_private_book(db, family, book_id, *, record=True):
    from .voice_store import invalidate_versions

    db.execute("UPDATE book SET deleted_at = ? WHERE id = ?", (now(), book_id))
    versions = [row["id"] for row in db.execute("SELECT id FROM book_version WHERE book_id = ?", (book_id,))]
    invalidate_versions(db, versions, record=record)
    db.execute("DELETE FROM shelf_entry WHERE family_id = ? AND book_id = ?", (family, book_id))
    db.execute("DELETE FROM book_page WHERE version_id IN (SELECT id FROM book_version WHERE book_id = ?)", (book_id,))
    db.execute("UPDATE book_version SET title = '', content_hash = '', status = 'deleted' WHERE book_id = ?", (book_id,))
    db.execute("DELETE FROM approval WHERE book_version_id IN (SELECT id FROM book_version WHERE book_id = ?)", (book_id,))


def _remove_private_book(db, actor, book_id):
    family = _parent(actor)
    book = _by_id(db, "book", book_id)
    if book["family_id"] != family or book["deleted_at"] is not None:
        raise APIError(404, "not_found")
    if db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name='read_along_story'").fetchone():
        from .read_along_story import remove_finished
        remove_finished(db, actor, book_id)
    _erase_private_book(db, family, book_id)
    return 204, None


def erase_unmanaged_family(db, family):
    """Close a family only after its last active adult account is gone."""
    if db.execute("""SELECT 1 FROM member WHERE family_id = ? AND revoked_at IS NULL
                     AND role IN ('parent', 'adult') AND adult = 1""", (family,)).fetchone():
        return False
    db.execute("UPDATE family SET closed_at = COALESCE(closed_at, ?) WHERE id = ?", (now(), family))
    for book in db.execute("SELECT id FROM book WHERE family_id = ? AND deleted_at IS NULL", (family,)).fetchall():
        _erase_private_book(db, family, book["id"], record=False)
    db.execute("DELETE FROM shelf_entry WHERE family_id = ?", (family,))
    db.execute("DELETE FROM approval WHERE family_id = ?", (family,))
    db.execute("DELETE FROM idempotency WHERE member_id IN (SELECT id FROM member WHERE family_id = ?)", (family,))
    db.execute("DELETE FROM session WHERE member_id IN (SELECT id FROM member WHERE family_id = ?)", (family,))
    db.execute("""UPDATE member SET revoked_at = COALESCE(revoked_at, ?), region = ''
                  WHERE family_id = ? AND role = 'child'""", (now(), family))
    return True


def _add_license(db, actor, body):
    require_admin(actor, "admin_editor")
    holder = _string(body, "holder", 120)
    source = _string(body, "source", 256)
    regions = body.get("regions")
    starts_at = body.get("startsAt")
    ends_at = body.get("endsAt")
    can_narrate = body.get("canNarrate")
    can_adapt = body.get("canAdapt")
    if not isinstance(regions, list) or not 1 <= len(regions) <= 250 or (
        "*" in regions and regions != ["*"]
    ) or type(starts_at) is not int or type(ends_at) is not int or not 0 <= starts_at < ends_at <= 253402300799:
        raise APIError(400, "invalid_license_scope")
    if type(can_narrate) is not bool or type(can_adapt) is not bool:
        raise APIError(400, "invalid_license_rights")
    regions = ["*"] if regions == ["*"] else sorted({_region(region) for region in regions})
    license_id = new_id()
    db.execute("INSERT INTO license VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL)",
               (license_id, holder, source, json.dumps(regions), starts_at, ends_at, can_narrate, can_adapt))
    audit(db, actor, "license_created", license_id)
    return 201, {"licenseId": license_id}


def _withdraw_license(db, actor, license_id):
    require_admin(actor, "admin_reviewer")
    grant = _by_id(db, "license", license_id)
    if grant["revoked_at"] is None:
        db.execute("UPDATE license SET revoked_at = ? WHERE id = ?", (now(), license_id))
        versions = db.execute(
            "SELECT book_version.id FROM book_version JOIN book ON book.id = book_version.book_id WHERE book.license_id = ?",
            (license_id,),
        ).fetchall()
        _invalidate(db, [row["id"] for row in versions])
        audit(db, actor, "license_withdrawn", license_id)
    return 204, None


def _review_or_publish(db, actor, version_id, action, body):
    require_admin(actor, "admin_reviewer")
    row = _by_id(db, "book_version", version_id)
    book = _by_id(db, "book", row["book_id"])
    if book["origin"] != "public" or book["deleted_at"] is not None:
        raise APIError(404, "not_found")
    if action == "review":
        if row["status"] != "draft" or body.get("decision") not in {"approved", "rejected"} or (
            body.get("contentHash") != row["content_hash"]
        ):
            raise APIError(409, "invalid_review")
        status = "reviewed" if body["decision"] == "approved" else "rejected"
        db.execute("UPDATE book_version SET status = ?, reviewed_by = ? WHERE id = ?", (status, actor["member"], version_id))
    elif action == "publish":
        if row["status"] != "reviewed" or row["safety_status"] != "passed" or row["safety_policy"] != SAFETY_POLICY:
            raise APIError(409, "review_required")
        current = _by_id(db, "book_version", book["current_version_id"])
        if row["version"] < current["version"]:
            raise APIError(409, "version_conflict")
        grant = _by_id(db, "license", book["license_id"])
        if grant["revoked_at"] is not None or not grant["starts_at"] <= now() < grant["ends_at"]:
            raise APIError(409, "license_inactive")
        db.execute("UPDATE book_version SET status = 'published' WHERE id = ?", (version_id,))
        db.execute("UPDATE book SET current_version_id = ? WHERE id = ?", (version_id, book["id"]))
        if current["id"] != version_id:
            db.execute("UPDATE book_version SET status = 'superseded' WHERE id = ?", (current["id"],))
            _invalidate(db, [current["id"]])
    else:
        if row["status"] != "published":
            raise APIError(409, "version_not_published")
        db.execute("UPDATE book_version SET status = 'withdrawn' WHERE id = ?", (version_id,))
        _invalidate(db, [version_id])
    audit(db, actor, "template_" + action, version_id)
    return 200, _version_payload(db, actor, _by_id(db, "book_version", version_id))


def _item_list(db, actor, source, query):
    page_size = query.get("limit", "20")
    cursor = query.get("cursor", "")
    category_id = query.get("categoryId", "")
    language = query.get("language", "")
    age_band = query.get("ageBand", "")
    try:
        page_size = int(page_size)
        if cursor:
            uuid.UUID(cursor)
    except ValueError as error:
        raise APIError(400, "invalid_pagination") from error
    if not 1 <= page_size <= 50:
        raise APIError(400, "invalid_pagination")
    if language and language not in LANGUAGES or age_band and age_band not in AGE_BANDS:
        raise APIError(400, "invalid_filters")
    params = []
    sql = "SELECT book.id AS book_id, v.id AS version_id FROM book "
    if source == "shelf":
        sql += """JOIN shelf_entry s ON s.book_id = book.id AND s.family_id = ?
                  JOIN book_version v ON v.id = s.version_id
                  WHERE book.deleted_at IS NULL"""
        params.append(_family(actor))
    else:
        sql += """JOIN book_version v ON v.id = book.current_version_id
                  WHERE book.deleted_at IS NULL AND book.origin = 'public' AND v.status = 'published'"""
    # Keep archived revisions addressable without advertising them on either shelf.
    archived = [entry["versionID"] for entry in read_along_books() if not entry["onShelf"]]
    if archived:
        sql += " AND v.id NOT IN (" + ",".join("?" for _ in archived) + ")"
        params.extend(archived)
    for target, value in (("book.category_id", category_id), ("v.language", language), ("v.age_band", age_band)):
        if value:
            sql += f" AND {target} = ?"
            params.append(value)
    sql += " AND book.id > ? ORDER BY book.id"
    params.append(cursor)
    results = []
    next_cursor = None
    for candidate in db.execute(sql, params):
        try:
            row = check_version(db, actor, candidate["version_id"])
        except APIError as error:
            if error.status != 404:
                raise
            continue
        if len(results) == page_size:
            next_cursor = results[-1]["bookId"]
            break
        results.append(_version_payload(db, actor, row))
    response = {"items": results}
    if next_cursor is not None:
        response["nextCursor"] = next_cursor
    return 200, response


def _shelf_update(db, actor, book_id, method, body):
    family_id = _parent(actor)
    if method == "DELETE":
        db.execute("DELETE FROM shelf_entry WHERE family_id = ? AND book_id = ?", (family_id, book_id))
        return 204, None
    book = _by_id(db, "book", book_id)
    version_id = _string(body, "versionId", 36, optional=True) or book["current_version_id"]
    row = check_version(db, actor, version_id or "")
    if row["book_id"] != book_id:
        raise APIError(404, "not_found")
    if book["origin"] == "private" and not _has_approval(db, actor, row):
        raise APIError(403, "version_approval_required")
    db.execute(
        """INSERT INTO shelf_entry VALUES (?, ?, ?, ?)
           ON CONFLICT(family_id, book_id) DO UPDATE SET version_id = excluded.version_id""",
        (family_id, book_id, version_id, now()),
    )
    return 200, _version_payload(db, actor, row)


def _read_detail(db, actor, book_id, version):
    if re.fullmatch(r"[0-9]{1,9}", version):
        row = db.execute("SELECT id FROM book_version WHERE book_id = ? AND version = ?",
                         (book_id, int(version))).fetchone()
        if row is None:
            raise APIError(404, "not_found")
        version = row["id"]
    row = check_version(db, actor, version)
    if row["book_id"] != book_id:
        raise APIError(404, "not_found")
    return 200, _version_payload(db, actor, row)


def _add_category(db, actor, body):
    require_admin(actor, "admin_editor")
    name = _string(body, "name", 100)
    if db.execute("SELECT 1 FROM category WHERE name = ?", (name,)).fetchone():
        raise APIError(409, "category_exists")
    category_id = new_id()
    db.execute("INSERT INTO category VALUES (?, ?)", (category_id, name))
    audit(db, actor, "category_created", category_id)
    return 201, {"id": category_id, "name": name}


def _admin_templates(db, actor, query):
    if actor["role"] not in {"admin_editor", "admin_reviewer"} or not actor["adult"]:
        raise APIError(403, "admin_role_required")
    cursor = query.get("cursor", "")
    try:
        if cursor:
            uuid.UUID(cursor)
    except ValueError as error:
        raise APIError(400, "invalid_pagination") from error
    versions = db.execute(
        """SELECT v.* FROM book_version v JOIN book ON book.id = v.book_id
           WHERE book.origin = 'public' AND v.id > ? ORDER BY v.id LIMIT 51""", (cursor,),
    ).fetchall()
    result = {"items": [_version_payload(db, actor, version) for version in versions[:50]]}
    if len(versions) > 50:
        result["nextCursor"] = versions[49]["id"]
    return 200, result


def handle(db, actor, method, path, body, *, query=None, if_match=None):
    """Handle core /v1 routes with the prefix already stripped."""
    query = query or {}
    parts = path.strip("/").split("/")
    if method == "GET":
        if path == "/session":
            return 200, {
                "familyId": actor["family"], "memberId": actor["member"], "role": actor["role"],
                "adult": actor["adult"], "region": actor["region"],
            }
        if path == "/categories":
            return 200, {"items": [dict(category) for category in db.execute("SELECT * FROM category ORDER BY name")]}
        if path in {"/catalog", "/shelf"}:
            return _item_list(db, actor, parts[0], query)
        if len(parts) == 4 and parts[0] == "books" and parts[2] == "versions":
            return _read_detail(db, actor, parts[1], parts[3])
        if path == "/admin/templates":
            return _admin_templates(db, actor, query)
        if path == "/admin/audit":
            require_admin(actor, "admin_ops")
            rows = db.execute("SELECT * FROM admin_audit ORDER BY recorded_at DESC, id LIMIT 50")
            return 200, {"items": [dict(row) for row in rows]}
    if method == "POST":
        if path == "/books":
            return _create_book(db, actor, body)
        if len(parts) == 3 and parts[0] == "books" and parts[2] == "versions":
            return _new_revision(db, actor, parts[1], body, if_match)
        if len(parts) == 3 and parts[0] == "versions" and parts[2] == "approvals":
            return _approve(db, actor, parts[1], body)
        if path == "/admin/categories":
            return _add_category(db, actor, body)
        if path == "/admin/licenses":
            return _add_license(db, actor, body)
        if len(parts) == 4 and parts[:2] == ["admin", "licenses"] and parts[3] == "withdraw":
            return _withdraw_license(db, actor, parts[2])
        if path == "/admin/templates":
            return _create_book(db, actor, body, public=True)
        if len(parts) == 4 and parts[:2] == ["admin", "templates"] and parts[3] == "versions":
            return _new_revision(db, actor, parts[2], body, if_match, public=True)
        if len(parts) == 4 and parts[:2] == ["admin", "versions"] and parts[3] in {"review", "publish", "withdraw"}:
            return _review_or_publish(db, actor, parts[2], parts[3], body)
    if len(parts) == 2 and parts[0] == "shelf" and method in {"PUT", "DELETE"}:
        return _shelf_update(db, actor, parts[1], method, body)
    if method == "DELETE":
        if path == "/sessions/current":
            db.execute("DELETE FROM session WHERE token_hash = ?", (actor["session_id"],))
            return 204, None
        if len(parts) == 2 and parts[0] == "books":
            return _remove_private_book(db, actor, parts[1])
        if len(parts) == 4 and parts[0] == "families" and parts[2:] == ["membership", "me"]:
            if _family(actor) != parts[1]:
                raise APIError(404, "not_found")
            from . import voice
            db.execute("UPDATE member SET revoked_at = ? WHERE id = ?", (now(), actor["member"]))
            db.execute("DELETE FROM session WHERE member_id = ?", (actor["member"],))
            voice.revoke_member(db, actor)
            return 204, None
    return None


def seed_demo(db):
    """Populate the private development directory with our original three-page story."""
    category_id = "59784aa9-a7e9-4f18-8def-389c371029ab"
    license_id = "ed15f089-fc92-4f57-937d-5dcfe48ca9cd"
    book_id = "4c304e18-7468-416e-9e83-5651d33721d2"
    _seed_bundled(db)
    exists = db.execute("SELECT current_version_id FROM book WHERE id = ?", (book_id,)).fetchone()
    if exists:
        return {"bookId": book_id, "versionId": exists["current_version_id"]}
    db.execute("INSERT OR IGNORE INTO category VALUES (?, 'Everyday discoveries')", (category_id,))
    db.execute(
        """INSERT OR IGNORE INTO license VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL)""",
        (license_id, "Xiaoya English project", "Original private development fixture", '["*"]',
         0, 4102444800, True, True),
    )
    db.execute("INSERT INTO book(id, origin, license_id, category_id) VALUES (?, 'public', ?, ?)",
               (book_id, license_id, category_id))
    content = _normalize_book({
        "title": "Pip's Paper Boat", "language": "en", "ageBand": "24-47",
        "pages": [
            {"text": "Pip folds a little blue boat."},
            {"text": "The boat floats in a bowl. Pip smiles."},
            {"text": "Pip waves to the boat. Good night, little boat!"},
        ],
    })
    version_id = _add_version(db, book_id, content, status="published")
    db.execute("UPDATE book SET current_version_id = ? WHERE id = ?", (version_id, book_id))
    return {"bookId": book_id, "versionId": version_id}

def _seed_bundled(db):
    """The immutable IDs and page text also identify the iOS bundled originals."""
    category = "d7345855-d220-4399-b562-abc250612511"
    license_id = "2f33eb58-543c-4b49-948f-30ab24acdfeb"
    db.execute("INSERT OR IGNORE INTO category VALUES (?, ?)", (category, "自然观察"))
    db.execute("INSERT OR IGNORE INTO license VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL)",
               (license_id, "小芽英语", "原创家庭共读与旁白许可", '["*"]', 0, 4102444800, True, True))
    originals = (
        ("31e74a08-7442-47ae-b067-d2d73b709901", "31e74a08-7442-47ae-b067-d2d73b709911",
         "Pip and the Little Seed", "en", [
             "Pip found a tiny seed beside the garden path. She tucked it into the soft brown earth.",
             "Each morning Pip brought a little water. One day, a green leaf peeked out to greet her.",
             "At last, a bright flower opened in the sun. A butterfly landed, and Pip sat beside her new friend."]),
        ("31e74a08-7442-47ae-b067-d2d73b709902", "31e74a08-7442-47ae-b067-d2d73b709912",
         "小皮和小种子", "zh-Hans", [
             "小皮在花园的小路旁找到一颗小小的种子。她把它轻轻埋进松软的泥土里。",
             "每天早晨，小皮都提来一点水。有一天，一片绿叶从泥土里探出头，向她问好。",
             "终于，一朵亮黄色的花在阳光里打开了。一只蝴蝶落下来，小皮坐在这位新朋友身边。"]),
    )
    for book_id, version_id, title, language, pages in originals:
        if db.execute("SELECT id FROM book WHERE id = ?", (book_id,)).fetchone():
            continue
        db.execute("INSERT INTO book(id, origin, license_id, category_id) VALUES (?, 'public', ?, ?)",
                   (book_id, license_id, category))
        content = _normalize_book({"title": title, "language": language, "ageBand": "24-47",
                                   "pages": [{"text": page} for page in pages]})
        _add_version(db, book_id, content, status="published", version_id=version_id)
        db.execute("UPDATE book SET current_version_id = ? WHERE id = ?", (version_id, book_id))


def read_along_books():
    root = Path(__file__).resolve().parents[1]
    media = root / "LevelTales" / "ReadAlongMedia"
    # Older versions must remain available for saved editions and permissions.
    sources = [root / "seed/read_along.json", media / "Classics/stories.json", media / "Extended/stories.json",
               media / "Storybooks/stories.json"]
    return [dict(entry, onShelf=(path.parent.name == "Classics" and entry.get("onShelf", True)))
            for path in sources for entry in json.loads(path.read_text(encoding="utf-8"))]


def seed_read_along(db):
    books = read_along_books()
    license_id = "28b7bf9d-af90-4477-9d55-19d5564c2309"
    db.execute("INSERT OR IGNORE INTO license VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL)",
               (license_id, "小芽英语", "声音伴读原创绘本", '["*"]', 0, 4102444800, True, True))
    for entry in books:
        book, version = entry["id"], entry["versionID"]
        grant = license_id
        if "storyCode" in entry:
            grant = str(uuid.uuid5(uuid.NAMESPACE_URL, "leveltales:asp:" + book))
            credit = "African Storybook / Global ASP " + entry["storyCode"] + " · CC BY 3.0 · https://creativecommons.org/licenses/by/3.0/"
            db.execute("INSERT OR IGNORE INTO license VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL)",
                       (grant, entry["source"], credit, '["*"]', 0, 4102444800, True, True))
        language = "zh-Hans" if entry["language"] == "zh-CN" else "en"
        joiner = "" if language == "zh-Hans" else " "
        if not db.execute("SELECT id FROM book WHERE id=?", (book,)).fetchone():
            category = str(uuid.uuid5(uuid.NAMESPACE_URL, "leveltales:read-along:" + entry["category"]))
            db.execute("INSERT OR IGNORE INTO category VALUES (?, ?)", (category, entry["category"]))
            db.execute("INSERT INTO book(id,origin,license_id,category_id) VALUES (?,'public',?,?)",
                       (book, grant, category))
            content = _normalize_book({
                "title": entry["title"], "language": language,
                "ageBand": "24-47" if entry["ageBand"] == "0–3" else "48-71",
                "pages": [{"text": joiner.join(page["sentences"])} for page in entry["pages"]],
            }, bundled=True)
            _add_version(db, book, content, status="published", version_id=version)
            db.execute("UPDATE book SET current_version_id=? WHERE id=?", (version, book))
        db.execute("INSERT OR IGNORE INTO read_along_timed_version VALUES (?)", (version,))
    return {"installed": len(books)}
