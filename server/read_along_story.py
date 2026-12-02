"""Private, resumable read-along generation backed by the regular SQLite worker."""
import base64
import json
import os
import re

from . import core, read_along_entitlements, voice
from .story_provider import MAX_IMAGE, configured_provider

SCHEMA = """
CREATE TABLE IF NOT EXISTS read_along_story (
    id TEXT PRIMARY KEY, family TEXT NOT NULL REFERENCES family(id),
    member TEXT NOT NULL REFERENCES member(id), request TEXT NOT NULL,
    brief TEXT NOT NULL, provider TEXT NOT NULL, state TEXT NOT NULL, created INTEGER NOT NULL,
    title TEXT, anchor TEXT, pages TEXT, lease TEXT, due INTEGER, error TEXT, failed_stage TEXT,
    book TEXT, version TEXT, hash TEXT, edition TEXT, audio_job TEXT,
    UNIQUE(member,request)
);
CREATE TABLE IF NOT EXISTS read_along_art (
    story TEXT NOT NULL REFERENCES read_along_story(id) ON DELETE CASCADE,
    page INTEGER NOT NULL, image BLOB NOT NULL, PRIMARY KEY(story,page)
);
"""
SUBMIT = re.compile(r"[a-z0-9-]{16,64}")
ROUTE = re.compile(r"/read-along/stories(?:/([a-f0-9-]+)(?:/([a-z]+)(?:/([0-9]+))?)?)?\Z")


def install(db):
    db.executescript(SCHEMA)


def _brief(body):
    theme = core._string(body, "theme", 160)
    name = core._string(body, "character", 28, optional=True)
    pages = body.get("pageCount")
    language = body.get("language")
    if language not in ("en", "zh-Hans") or type(pages) is not int or pages not in (6, 8, 12):
        raise core.APIError(422, "invalid_story_format")
    core._safety(theme)
    if name:
        core._safety(name)
    return {"theme": theme, "character": name, "pageCount": pages, "language": language}


def _validate_text(rows, brief, title):
    if not isinstance(rows, list) or len(rows) != brief["pageCount"]:
        raise core.APIError(422, "invalid_story_format")
    checked = core._normalize_book({"title": title, "language": brief["language"], "ageBand": "24-47",
                                    "pages": [{"text": text} for text in rows]})
    return checked["title"], [page["text"] for page in checked["pages"]]


def _owned(db, actor, identifier):
    row = db.execute("SELECT * FROM read_along_story WHERE id=? AND family=? AND member=?",
                     (identifier, actor["family"], actor["member"])).fetchone()
    if row is None:
        raise core.APIError(404, "not_found")
    return row


def _status(db, row):
    state, error = row["state"], row["error"]
    if state == "audio":
        job = db.execute("SELECT * FROM voice_job WHERE id=?", (row["audio_job"],)).fetchone()
        if job and job["status"] == "succeeded":
            state = "ready"
        elif not job or job["status"] in {"failed", "cancelled"}:
            state = "audio_failed"
            error = job["error"] if job else "audio_unavailable"
    art = [item["page"] for item in db.execute("SELECT page FROM read_along_art WHERE story=? ORDER BY page", (row["id"],))]
    return {"id": row["id"], "state": state, "title": row["title"], "brief": json.loads(row["brief"]),
            "pages": json.loads(row["pages"]) if row["pages"] else [], "art": art, "error": error,
            "bookId": row["book"], "versionId": row["version"], "contentHash": row["hash"],
            "editionId": row["edition"], "audioJobId": row["audio_job"]}


def _publish(db, actor, row, body):
    if "ageBand" in body:
        raise core.APIError(422, "invalid_story_format")
    brief = json.loads(row["brief"])
    if row["state"] == "audio":
        status = _status(db, row)
        if body.get("voiceRevisionId") is None and status["state"] == "audio_failed":
            db.execute("UPDATE read_along_story SET state='ready',edition=NULL,audio_job=NULL WHERE id=?", (row["id"],))
            return
        if status["state"] == "audio_failed" and body.get("voiceRevisionId") is not None:
            prior = core._by_id(db, "voice_job", row["audio_job"])
            voice.retry_job(db, actor, prior)
        return
    if row["state"] == "ready":
        return
    if row["state"] != "review_art" or body.get("confirm") is not True:
        raise core.APIError(409, "story_review_required")
    if len(_status(db, row)["art"]) != brief["pageCount"]:
        raise core.APIError(409, "story_art_incomplete")
    _, book = core._create_book(db, actor, {
        "title": row["title"], "language": brief["language"], "ageBand": "24-47",
        "pages": [{"text": text} for text in json.loads(row["pages"])],
    })
    core._approve(db, actor, book["versionId"], {"decision": "approved", "contentHash": book["contentHash"]})
    db.execute("INSERT INTO read_along_timed_version VALUES (?)", (book["versionId"],))
    revision = body.get("voiceRevisionId")
    edition = None
    if revision is not None:
        _, edition = voice.enqueue_edition(db, actor, book["versionId"], {"voiceRevisionId": revision})
    db.execute("""UPDATE read_along_story SET state=?,book=?,version=?,hash=?,edition=?,audio_job=? WHERE id=?""",
               ("audio" if edition else "ready", book["bookId"], book["versionId"], book["contentHash"],
                edition["editionId"] if edition else None, edition["jobId"] if edition else None, row["id"]))


def handle(db, actor, method, path, body):
    match = ROUTE.fullmatch(path)
    if not match:
        return None
    core._parent(actor)
    if not actor["adult"]:
        raise core.APIError(403, "adult_verification_required")
    identifier, action, page = match.groups()
    if identifier is None:
        if method == "GET":
            items = db.execute("""SELECT * FROM read_along_story WHERE family=? AND member=?
                                ORDER BY created DESC LIMIT 20""", (actor["family"], actor["member"]))
            return 200, {"items": [_status(db, item) for item in items]}
        if method != "POST":
            raise core.APIError(404, "not_found")
        brief = json.dumps(_brief(body), ensure_ascii=False, sort_keys=True)
        request = body.get("requestId")
        if not isinstance(request, str) or not SUBMIT.fullmatch(request):
            raise core.APIError(422, "invalid_request_id")
        existing = db.execute("SELECT * FROM read_along_story WHERE member=? AND request=?",
                              (actor["member"], request)).fetchone()
        if existing:
            if existing["brief"] != brief:
                raise core.APIError(409, "idempotency_conflict")
            return 200, _status(db, existing)
        read_along_entitlements.require_story_slot(db, actor["family"])
        identifier = core.new_id()
        mode = os.environ.get("LEVELTALES_STORY_PROVIDER", "fixture")
        db.execute("""INSERT INTO read_along_story(id,family,member,request,brief,provider,state,created)
                       VALUES (?,?,?,?,?,?,'queued_text',?)""",
                   (identifier, actor["family"], actor["member"], request, brief, mode, core.now()))
        return 202, _status(db, _owned(db, actor, identifier))

    row = _owned(db, actor, identifier)
    if method == "GET" and action is None:
        return 200, _status(db, row)
    if method == "GET" and action == "art" and page:
        asset = db.execute("SELECT image FROM read_along_art WHERE story=? AND page=?", (identifier, int(page))).fetchone()
        if asset is None:
            raise core.APIError(404, "not_found")
        return 200, {"image": base64.b64encode(asset["image"]).decode("ascii")}
    if method != "POST" or not action:
        raise core.APIError(404, "not_found")
    state = row["state"]
    if action == "edit" and state in {"review_text", "review_art"}:
        original = json.loads(row["pages"])
        title, pages = _validate_text(body.get("pages"), json.loads(row["brief"]), body.get("title", row["title"]))
        for index, (before, after) in enumerate(zip(original, pages), 1):
            if before != after:
                db.execute("DELETE FROM read_along_art WHERE story=? AND page=?", (identifier, index))
        db.execute("UPDATE read_along_story SET state='review_text',title=?,pages=? WHERE id=?",
                   (title, json.dumps(pages, ensure_ascii=False), identifier))
    elif action == "illustrate" and state == "review_text":
        db.execute("UPDATE read_along_story SET state='queued_art' WHERE id=?", (identifier,))
    elif action == "redraw" and state == "review_art" and page and 1 <= int(page) <= len(json.loads(row["pages"])):
        db.execute("DELETE FROM read_along_art WHERE story=? AND page=?", (identifier, int(page)))
        db.execute("UPDATE read_along_story SET state='queued_art' WHERE id=?", (identifier,))
    elif action == "retry" and state == "failed":
        db.execute("UPDATE read_along_story SET state=?,error=NULL,failed_stage=NULL WHERE id=?",
                   (row["failed_stage"], identifier))
    elif action == "publish":
        _publish(db, actor, row, body)
    else:
        raise core.APIError(409, "story_state_conflict")
    return 200, _status(db, _owned(db, actor, identifier))


def erase_member(db, member):
    db.execute("DELETE FROM read_along_story WHERE member=?", (member,))


def worker(db, provider=None):
    with voice.write_transaction(db):
        now = core.now()
        row = db.execute("""SELECT * FROM read_along_story
            WHERE state IN ('queued_text','queued_art') OR (state IN ('writing','drawing') AND due<=?)
            ORDER BY created,id LIMIT 1""", (now,)).fetchone()
        if row is None:
            return False
        writing = row["state"] in {"queued_text", "writing"}
        lease = core.new_id()
        state = "writing" if writing else "drawing"
        identifier = row["id"]
        db.execute("UPDATE read_along_story SET state=?,lease=?,due=? WHERE id=?",
                   (state, lease, now + 180, identifier))
        if not writing:
            pages = json.loads(row["pages"])
            index = next((n for n in range(1, len(pages) + 1) if db.execute(
                "SELECT 1 FROM read_along_art WHERE story=? AND page=?", (identifier, n)).fetchone() is None), None)
    try:
        if row["provider"] != os.environ.get("LEVELTALES_STORY_PROVIDER", "fixture"):
            raise core.APIError(409, "story_provider_mode_changed")
        engine = provider if provider is not None else configured_provider()
        if writing:
            brief = json.loads(row["brief"])
            raw = engine.write(brief)
            if not isinstance(raw, dict):
                raise core.APIError(422, "invalid_story_format")
            title, texts = _validate_text(raw.get("pages"), brief, raw.get("title"))
            anchor = core._string(raw, "anchor", 280)
            core._safety(anchor)
        elif index is not None:
            image = engine.draw(row["anchor"], pages[index - 1])
            if not valid_image(image):
                raise core.APIError(502, "invalid_story_image", retryable=True)

        with voice.write_transaction(db):
            held = db.execute("SELECT 1 FROM read_along_story WHERE id=? AND lease=?", (identifier, lease)).fetchone()
            if held:
                if writing:
                    db.execute("""UPDATE read_along_story SET state='review_text',title=?,pages=?,anchor=?,
                                  lease=NULL,due=NULL WHERE id=?""",
                               (title, json.dumps(texts, ensure_ascii=False), anchor, identifier))
                elif index is None:
                    db.execute("UPDATE read_along_story SET state='review_art',lease=NULL,due=NULL WHERE id=?", (identifier,))
                else:
                    db.execute("INSERT INTO read_along_art VALUES (?,?,?)", (identifier, index, image))
                    complete = db.execute("SELECT COUNT(*) FROM read_along_art WHERE story=?", (identifier,)).fetchone()[0]
                    db.execute("UPDATE read_along_story SET state=?,lease=NULL,due=NULL WHERE id=?",
                               ("review_art" if complete == len(pages) else "queued_art", identifier))
    except core.APIError as error:
        with voice.write_transaction(db):
            db.execute("""UPDATE read_along_story SET state='failed',error=?,failed_stage=?,lease=NULL,due=NULL
                          WHERE id=? AND lease=?""",
                       (error.code, "queued_text" if writing else "queued_art", identifier, lease))
    return True


def valid_image(image):
    return isinstance(image, bytes) and len(image) <= MAX_IMAGE and (
        image.startswith(b"\x89PNG\r\n\x1a\n") or image.startswith(b"\xff\xd8")
    )
