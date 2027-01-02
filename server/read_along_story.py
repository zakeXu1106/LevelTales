"""Private, resumable read-along generation backed by the regular SQLite worker."""
import base64
import hashlib
import json
import os
import re
from collections import Counter

from . import family_story, story_editor, core, read_along_entitlements, read_along_system_story, voice, voice_store, voice_roles
from .provider import ProviderError, quality_check
from .story_provider import MAX_IMAGE, configured_provider, normalize_written_story

SCHEMA = """
CREATE TABLE IF NOT EXISTS read_along_story (
    id TEXT PRIMARY KEY, family TEXT NOT NULL REFERENCES family(id),
    member TEXT NOT NULL REFERENCES member(id), request TEXT NOT NULL,
    brief TEXT NOT NULL, provider TEXT NOT NULL, state TEXT NOT NULL, created INTEGER NOT NULL,
    title TEXT, anchor TEXT, pages TEXT, lease TEXT, due INTEGER, error TEXT, failed_stage TEXT,
    book TEXT, version TEXT, hash TEXT, edition TEXT, audio_job TEXT,
    UNIQUE(member,request)
);
CREATE TABLE IF NOT EXISTS story_art_review (
    story TEXT NOT NULL REFERENCES read_along_story(id) ON DELETE CASCADE,
    page INTEGER NOT NULL, candidate INTEGER NOT NULL, note TEXT NOT NULL,
    PRIMARY KEY(story,page,candidate)
);
CREATE TABLE IF NOT EXISTS family_portrait (
    id TEXT PRIMARY KEY, member TEXT NOT NULL REFERENCES member(id), family TEXT NOT NULL REFERENCES family(id),
    provider TEXT NOT NULL, declaration TEXT NOT NULL, created INTEGER NOT NULL, image BLOB, revoked INTEGER
);
CREATE TABLE IF NOT EXISTS story_cost (
    story TEXT NOT NULL REFERENCES read_along_story(id) ON DELETE CASCADE,
    provider TEXT NOT NULL, stage TEXT NOT NULL, page INTEGER NOT NULL,
    estimate INTEGER NOT NULL, created INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS cost_by_story ON story_cost(story);
CREATE TABLE IF NOT EXISTS family_art_attempt (
    story TEXT NOT NULL REFERENCES read_along_story(id) ON DELETE CASCADE,
    page INTEGER NOT NULL, reason TEXT NOT NULL, created INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS read_along_redraw (
    story TEXT PRIMARY KEY REFERENCES read_along_story(id) ON DELETE CASCADE,
    page INTEGER NOT NULL, image BLOB
);
CREATE TABLE IF NOT EXISTS read_along_plan (
    id TEXT PRIMARY KEY, family TEXT NOT NULL REFERENCES family(id),
    member TEXT NOT NULL REFERENCES member(id), request TEXT NOT NULL,
    brief TEXT NOT NULL, provider TEXT NOT NULL, state TEXT NOT NULL,
    created INTEGER NOT NULL, pages TEXT, original_pages TEXT, lease TEXT, due INTEGER,
    archived_at INTEGER, error TEXT, story TEXT REFERENCES read_along_story(id) ON DELETE CASCADE,
    UNIQUE(member,request)
);
CREATE TABLE IF NOT EXISTS read_along_story_restart (
    story TEXT NOT NULL REFERENCES read_along_story(id) ON DELETE CASCADE,
    request TEXT NOT NULL,
    PRIMARY KEY(story,request)
);
CREATE TABLE IF NOT EXISTS read_along_art (
    story TEXT NOT NULL REFERENCES read_along_story(id) ON DELETE CASCADE,
    page INTEGER NOT NULL, image BLOB NOT NULL, PRIMARY KEY(story,page)
);
"""
SUBMIT = re.compile(r"[a-z0-9-]{16,64}")
ROUTE = re.compile(r"/read-along/stories(?:/([a-f0-9-]+)(?:/([a-z]+)(?:/([0-9]+))?)?)?\Z")


def install(db):
    db.executescript(SCHEMA + read_along_system_story.SCHEMA)
    if "focus" not in {column[1] for column in db.execute("PRAGMA table_info(read_along_redraw)")}:
        db.execute("ALTER TABLE read_along_redraw ADD COLUMN focus TEXT")
    if "history" not in {column[1] for column in db.execute("PRAGMA table_info(read_along_plan)")}:
        db.execute("ALTER TABLE read_along_plan ADD COLUMN history TEXT NOT NULL DEFAULT '[]'")
    if "review_key" not in {column[1] for column in db.execute("PRAGMA table_info(read_along_story)")}:
        db.execute("ALTER TABLE read_along_story ADD COLUMN review_key TEXT")
    with db:
        db.execute("UPDATE read_along_story SET review_key=lower(hex(randomblob(16))) WHERE review_key IS NULL AND state!='removed'")


def _change_review(db, story):
    db.execute("UPDATE read_along_story SET review_key=? WHERE id=?", (core.new_id(), story))


def _check_review(row, body):
    if not row["review_key"] or body.get("reviewKey") != row["review_key"]:
        raise core.APIError(409, "story_review_changed")



TWIST_STYLES = {"", "companion_oops", "kid_boss"}


def _parse_twist_style(body):
    if "twistStyle" not in body or body.get("twistStyle") is None:
        return None
    value = body.get("twistStyle")
    if not isinstance(value, str) or value not in TWIST_STYLES:
        raise core.APIError(422, "invalid_story_format")
    return value


def _brief(body):
    theme = core._string(body, "theme", 160)
    name = core._string(body, "character", 28, optional=True)
    pages = body.get("pageCount")
    language = body.get("language")
    if language not in ("en", "zh-Hans") or type(pages) is not int or pages not in (6, 8, 10, 12, 16):
        raise core.APIError(422, "invalid_story_format")
    if pages == 16 and not body.get("template"):
        raise core.APIError(422, "invalid_story_format")
    core._safety(theme)
    if name:
        core._safety(name)
    age_band = body.get("ageBand", "24-47")
    if not isinstance(age_band, str) or age_band not in core.AGE_BANDS:
        raise core.APIError(422, "invalid_story_format")
    twist_style = _parse_twist_style(body)
    options = {"ageBand": age_band, "theme": theme, "character": name,
               "pageCount": pages, "language": language}
    if twist_style:
        options["twistStyle"] = twist_style
    return family_story.configure(options, body)


def _check_family_language(pages):
    # Narrow, high-risk phrases only. Ordinary fear and crying are valid themes.
    for text in pages:
        compact = re.sub(r"[\s，。！？、,!.？]+", "", text)
        if re.search(r"(再哭|不听话|不睡觉)(爸爸|妈妈|爸妈)?(就)?不要你了|不能告诉(爸爸妈妈|任何大人)|只有坏孩子才会哭", compact):
            raise core.APIError(422, "content_safety_rejected")


def _validate_text(rows, brief, title):
    if not isinstance(rows, list) or len(rows) != brief["pageCount"]:
        raise core.APIError(422, "invalid_story_format")
    checked = core._normalize_book({"title": title, "language": brief["language"], "ageBand": brief.get("ageBand", "24-47"),
                                    "pages": [{"text": text} for text in rows]}, long_story=bool(brief.get("template")))
    texts = [page["text"] for page in checked["pages"]]
    _check_family_language([checked["title"], *texts])
    return checked["title"], texts


_GENERATED_META_KEYS = ("editorReview", "title", "visualActions", "interactionCues", "refrain", "parentHook")


def _strip_generated_meta(brief_json):
    data = json.loads(brief_json) if isinstance(brief_json, str) else dict(brief_json)
    for key in _GENERATED_META_KEYS:
        data.pop(key, None)
    return data


def _extract_story_meta(raw, page_count):
    meta = {}
    for field, limit in (("visualActions", 280), ("interactionCues", 160)):
        values = raw.get(field)
        if isinstance(values, list) and len(values) == page_count:
            cleaned = []
            for item in values:
                text = item.strip()[:limit] if isinstance(item, str) else ""
                if text:
                    core._safety(text)
                    _check_family_language([text])
                cleaned.append(text)
            if any(cleaned):
                meta[field] = cleaned
    refrain = raw.get("refrain")
    if isinstance(refrain, str) and refrain.strip():
        clean_refrain = refrain.strip()[:120]
        core._safety(clean_refrain)
        _check_family_language([clean_refrain])
        meta["refrain"] = clean_refrain
    return meta


def _extract_outline_meta(raw):
    if not isinstance(raw, dict):
        return {}
    meta = {}
    for field, limit in (("title", 80), ("parentHook", 180), ("refrain", 120)):
        value = raw.get(field)
        if isinstance(value, str) and value.strip():
            clean = (" ".join(value.splitlines()).strip()[:limit]
                     if field == "title" else value.strip()[:limit])
            if not clean:
                continue
            core._safety(clean)
            _check_family_language([clean])
            meta[field] = clean
    return meta


def _choose_story_title(raw_title, brief):
    outline_title = brief.get("title") if isinstance(brief, dict) else None
    outline_title = outline_title.strip() if isinstance(outline_title, str) else ""
    candidate = raw_title.strip() if isinstance(raw_title, str) else ""
    if not candidate:
        return outline_title or raw_title
    if outline_title:
        template = brief.get("template")
        scene_title = family_story.SCENES.get(template, {}).get("title", "") if template else ""
        generic = {
            str(brief.get("theme") or "").strip().lower(),
            str(template or "").strip().lower(),
            str(scene_title or "").strip().lower(),
        }
        generic.discard("")
        if candidate.lower() in generic and outline_title.lower() not in generic:
            return outline_title
    return candidate


def _owned(db, actor, identifier):
    row = db.execute("SELECT * FROM read_along_story WHERE id=? AND family=? AND member=?",
                     (identifier, actor["family"], actor["member"])).fetchone()
    if row is None or row["state"] == "removed":
        raise core.APIError(404, "not_found")
    return row


MANUAL_LIMIT = 2
EXTRA_INITIAL_ATTEMPTS = 3  # edited pages and retries only


def _repair_limit(page_count):
    return max(2, page_count // 4)


def _status(db, row):
    state, error = row["state"], row["error"]
    restarts = db.execute("SELECT COUNT(*) FROM read_along_story_restart WHERE story=?", (row["id"],)).fetchone()[0]
    if state == "audio":
        job = db.execute("SELECT * FROM voice_job WHERE id=?", (row["audio_job"],)).fetchone()
        if job and job["status"] == "succeeded":
            state = "ready"
        elif not job or job["status"] in {"failed", "cancelled"}:
            state = "audio_failed"
            error = job["error"] if job else "audio_unavailable"
    if state == "system_audio":
        system = db.execute("SELECT state,error FROM story_system_job WHERE story=?", (row["id"],)).fetchone()
        if system and system["state"] == "succeeded":
            state = "ready"
        elif not system or system["state"] == "failed":
            state = "audio_failed"
            error = system["error"] if system else "system_narration_invalid"
        else:
            state = "audio"
    segment_progress = None
    if state == "review_art":
        planned = db.execute("""SELECT page,segment,text,state FROM read_along_revoice
            WHERE story=? AND request LIKE 'plan-%'""", (row["id"],)).fetchall()
        counts = Counter(item["state"] for item in planned if _current_segment(row, item))
        if counts.get("queued", 0) or counts.get("running", 0):
            state = "preparing_audio"
            segment_progress = {"completed": counts.get("succeeded", 0), "total": sum(counts.values())}
        elif counts.get("failed", 0):
            error = "story_segment_preparation_failed"
    clips = []
    if state == "review_art":
        rows = db.execute("""SELECT r.* FROM read_along_revoice r JOIN voice_media m ON m.id=r.asset
            WHERE r.story=? AND r.state='succeeded' AND m.expires_at>? AND m.deleted_at IS NULL
            ORDER BY r.created DESC,r.rowid DESC""", (row["id"], core.now())).fetchall()
        seen = set()
        for clip in rows:
            mark = (clip["page"], clip["segment"], clip["revision"])
            if mark not in seen and _current_segment(row, clip):
                seen.add(mark)
                clips.append({"id": clip["id"], "page": clip["page"], "segment": clip["segment"],
                              "voiceRevisionId": clip["revision"]})
    art = [item["page"] for item in db.execute("SELECT page FROM read_along_art WHERE story=? ORDER BY page", (row["id"],))]
    pending = db.execute("SELECT page,focus FROM read_along_redraw WHERE story=? AND image IS NOT NULL", (row["id"],)).fetchone()
    brief = json.loads(row["brief"])
    attempts = Counter(item[0] for item in db.execute(
        "SELECT reason FROM family_art_attempt WHERE story=?", (row["id"],)))
    remaining = max(0, MANUAL_LIMIT - attempts["manual"])
    scene, emotion = voice_roles.theme_metadata(brief["theme"])
    reviews = {r["page"]: r["note"] for r in db.execute(
        "SELECT page,note FROM story_art_review WHERE story=? AND candidate=0", (row["id"],))}
    notes = {str(n): reviews.get(n, "manual") for n in art if reviews.get(n, "manual")}
    pages_list = json.loads(row["pages"]) if row["pages"] else []
    result = {"reviewNotes": notes, "focusPages": sorted(map(int, notes)),
              "aiReviewed": row["provider"] != "fixture" and all(n in reviews for n in art) and bool(art),
              "scene": brief.get("scene", scene), "emotion": emotion,
              "canRedraw": remaining > 0,
              "redrawsRemaining": remaining if "template" in brief else None,
              "reviewKey": row["review_key"], "candidatePage": pending["page"] if pending else None,
              "id": row["id"], "state": state, "systemNarration": row["state"] == "system_audio", "title": row["title"], "brief": brief,
              "pages": pages_list, "art": art, "error": error,
              "bookId": row["book"], "versionId": row["version"], "contentHash": row["hash"],
              "editionId": row["edition"], "audioJobId": row["audio_job"], "segmentProgress": segment_progress, "segmentClips": clips, "restartsRemaining": max(0, 3 - restarts)}
    cues = brief.get("interactionCues")
    if (isinstance(cues, list) and pages_list and len(cues) == len(pages_list)
            and all(isinstance(item, str) for item in cues) and any(item.strip() for item in cues)):
        result["interactionCues"] = [item.strip() for item in cues]
    refrain = brief.get("refrain")
    if isinstance(refrain, str) and refrain.strip():
        result["refrain"] = refrain.strip()
    return result


def _publish(db, actor, row, body):
    if "ageBand" in body:
        raise core.APIError(422, "invalid_story_format")
    brief = json.loads(row["brief"])
    if row["state"] == "system_audio":
        job = db.execute("SELECT * FROM story_system_job WHERE story=?", (row["id"],)).fetchone()
        if job["state"] != "failed":
            return
        if body.get("useTemporarySpeech") is True:
            read_along_entitlements.require_story_slot(db, actor["family"], row["id"])
            db.execute("UPDATE read_along_story SET state='ready' WHERE id=?", (row["id"],))
        elif body.get("retry") is True:
            if job["attempts"] >= 3:
                raise core.APIError(429, "story_system_retry_limit")
            read_along_entitlements.require_story_slot(db, actor["family"], row["id"])
            db.execute("UPDATE story_system_job SET state='queued',error=NULL,due=NULL,attempts=attempts+1 WHERE story=?", (row["id"],))
        return
    if row["state"] == "audio":
        status = _status(db, row)
        if status["state"] == "audio_failed" and body.get("useTemporarySpeech") is True:
            read_along_entitlements.require_story_slot(db, actor["family"], row["id"])
            db.execute("UPDATE read_along_story SET state='ready',edition=NULL,audio_job=NULL WHERE id=?", (row["id"],))
            return
        if status["state"] == "audio_failed" and body.get("voiceRevisionId") is not None:
            prior = core._by_id(db, "voice_job", row["audio_job"])
            voice.retry_job(db, actor, prior)
        elif status["state"] == "audio_failed":
            raise core.APIError(409, "story_review_required")
        return
    if row["state"] == "ready":
        return
    if row["state"] != "review_art" or body.get("confirm") is not True:
        raise core.APIError(409, "story_review_required")
    _check_review(row, body)
    overview = _status(db, row)
    if "approvedPages" in body:  # Older clients explicitly confirmed every page.
        approved = body["approvedPages"]
        expected = list(range(1, brief["pageCount"] + 1))
    else:
        approved = body.get("focusPages", [])
        expected = sorted(map(int, overview["reviewNotes"]))
        if row["provider"] == "fixture" and "focusPages" not in body:
            expected = []
    if (not isinstance(approved, list) or any(type(i) is not int for i in approved)
            or sorted(approved) != expected):
        raise core.APIError(409, "story_review_required")
    if overview["candidatePage"] is not None:
        raise core.APIError(409, "story_choose_art")
    if overview["state"] == "preparing_audio":
        raise core.APIError(409, "story_audio_in_progress")
    if len(overview["art"]) != brief["pageCount"]:
        raise core.APIError(409, "story_art_incomplete")
    _, book = core._create_book(db, actor, {
        "title": row["title"], "language": brief["language"], "ageBand": brief.get("ageBand", "24-47"),
        "pages": [{"text": text} for text in json.loads(row["pages"])],
    }, long_story=bool(brief.get("template")))
    core._approve(db, actor, book["versionId"], {"decision": "approved", "contentHash": book["contentHash"]})
    db.execute("INSERT INTO read_along_timed_version VALUES (?)", (book["versionId"],))
    revision = body.get("voiceRevisionId")
    if brief.get("moonEdition") and brief.get("voiceRevisionId") and not revision:
        raise core.APIError(409, "voice_not_active")
    edition = None
    if revision is not None:
        _, edition = voice.enqueue_edition(db, actor, book["versionId"], {"voiceRevisionId": revision}, story_id=row["id"])
    if "scene" in body:
        if body["scene"] not in voice_roles.SCENES:
            raise core.APIError(422, "invalid_story_format")
        brief["scene"] = body["scene"]
        db.execute("UPDATE read_along_story SET brief=? WHERE id=?",
                   (json.dumps(brief, ensure_ascii=False, sort_keys=True), row["id"]))
    system = edition is None and read_along_system_story.enabled()
    if system:
        read_along_system_story.enqueue(db, row, body.get("voiceVariant"))
    db.execute("""UPDATE read_along_story SET state=?,book=?,version=?,hash=?,edition=?,audio_job=? WHERE id=?""",
               ("audio" if edition else "system_audio" if system else "ready", book["bookId"], book["versionId"], book["contentHash"],
                edition["editionId"] if edition else None, edition["jobId"] if edition else None, row["id"]))


PLAN_ROUTE = re.compile(r"/read-along/plans(?:/([a-f0-9-]+)(?:/(confirm|archive|restore|retry|regenerate))?)?\Z")
PLAN_RETENTION = 7 * 24 * 60 * 60


def _plan_json(row):
    pages = json.loads(row["pages"]) if row["pages"] else []
    initial = json.loads(row["original_pages"]) if row["original_pages"] else []
    brief = json.loads(row["brief"])
    result = {"id": row["id"], "state": row["state"], "brief": brief,
              "pages": pages, "edited": [a != b for a, b in zip(pages, initial)],
              "error": row["error"], "storyId": row["story"], "history": json.loads(row["history"])}
    for key in ("title", "parentHook", "refrain"):
        value = brief.get(key)
        if isinstance(value, str) and value.strip():
            result[key] = value.strip()
    return result


def _plan_pages(body, brief):
    pages = body.get("pages")
    if not isinstance(pages, list) or len(pages) != brief["pageCount"]:
        raise core.APIError(422, "invalid_story_format")
    for line in pages:
        if not isinstance(line, str) or not 1 <= len(line.strip()) <= 160 or "\n" in line:
            raise core.APIError(422, "invalid_story_format")
        core._safety(line)
    _check_family_language(pages)
    return [line.strip() for line in pages]


def _find_plan(db, actor, identifier):
    row = db.execute("SELECT * FROM read_along_plan WHERE id=? AND family=? AND member=?",
                     (identifier, actor["family"], actor["member"])).fetchone()
    if not row or (row["archived_at"] is not None and core.now() - row["archived_at"] >= PLAN_RETENTION):
        raise core.APIError(404, "not_found")
    return row


def _prequel(db, actor, identifier):
    source = _owned(db, actor, identifier)
    if not source["book"] or _status(db, source)["state"] != "ready":
        raise core.APIError(409, "prequel_unavailable")
    return source


def _plan_route(db, actor, method, match, body):
    identifier, action = match.groups()
    if identifier is None and method == "GET":
        rows = db.execute("""SELECT * FROM read_along_plan WHERE family=? AND member=? AND state<>'confirmed'
            AND (archived_at IS NULL OR archived_at>?) ORDER BY created DESC LIMIT 20""",
                          (actor["family"], actor["member"], core.now() - PLAN_RETENTION))
        return 200, {"items": [_plan_json(row) for row in rows]}
    if identifier is None and method == "POST":
        request = body.get("requestId")
        if not isinstance(request, str) or not SUBMIT.fullmatch(request):
            raise core.APIError(422, "invalid_request_id")
        options = _brief(body)
        if body.get("moonEdition") is True:
            if (options.get("template") != "trip" or options["language"] != "zh-Hans"
                    or options["pageCount"] != len(family_story.MOON_BOARD)
                    or body.get("previousStory") or body.get("portraitID")):
                raise core.APIError(422, "invalid_family_template")
            options["moonEdition"] = True
            options["theme"] = family_story.MOON_TITLE
        if "previousStory" in body and "template" in options:
            source = _prequel(db, actor, core._string(body, "previousStory", 36))
            prior = json.loads(source["brief"])
            options.update(previousStory=source["id"], seriesId=prior.get("seriesId") or source["book"],
                           episodeNo=prior.get("episodeNo", 1) + 1)
            if not options.get("character") and prior.get("character"):
                options["character"] = prior["character"]
        if "portraitID" in body and "template" in options:
            record = family_story.portrait(db, actor, core._string(body, "portraitID", 36))
            options["portraitID"] = record["id"]
        requested_voice = body.get("voiceRevisionId")
        if requested_voice is not None:
            if not isinstance(requested_voice, str):
                raise core.APIError(422, "invalid_story_segment")
            voice.active_revision(db, requested_voice, actor["family"])
            options["voiceRevisionId"] = requested_voice
        brief = json.dumps(options, ensure_ascii=False, sort_keys=True)
        existing = db.execute("SELECT * FROM read_along_plan WHERE member=? AND request=?",
                              (actor["member"], request)).fetchone()
        if existing:
            if _strip_generated_meta(existing["brief"]) != _strip_generated_meta(brief):
                raise core.APIError(409, "idempotency_conflict")
            return 200, _plan_json(_find_plan(db, actor, existing["id"]))
        count = db.execute("SELECT COUNT(*) FROM read_along_plan WHERE family=? AND state IN ('queued','running')",
                           (actor["family"],)).fetchone()[0]
        if count >= 3:
            raise core.APIError(429, "outline_limit")
        identifier = core.new_id()
        db.execute("""INSERT INTO read_along_plan(id,family,member,request,brief,provider,state,created)
            VALUES (?,?,?,?,?,?,'queued',?)""", (identifier, actor["family"], actor["member"],
            request, brief, os.environ.get("LEVELTALES_STORY_PROVIDER", "fixture"), core.now()))
        return 202, _plan_json(_find_plan(db, actor, identifier))

    row = _find_plan(db, actor, identifier)
    if method == "GET" and action is None:
        return 200, _plan_json(row)
    if method != "POST":
        raise core.APIError(404, "not_found")
    state = row["state"]
    if action == "confirm":
        if state not in {"draft", "confirmed"}:
            raise core.APIError(409, "story_state_conflict")
        brief = json.loads(row["brief"])
        pages = _plan_pages(body, brief)
        if state == "confirmed":
            if json.loads(row["pages"]) != pages:
                raise core.APIError(409, "idempotency_conflict")
            return 200, _plan_json(row)
        if brief.get("previousStory"):
            _prequel(db, actor, brief["previousStory"])
        if brief.get("portraitID"):
            family_story.portrait(db, actor, brief["portraitID"])
        if brief.get("moonEdition") and pages != family_story.moon_pages(brief):
            raise core.APIError(422, "invalid_story_format")
        if brief.get("voiceRevisionId"):
            voice.active_revision(db, brief["voiceRevisionId"], actor["family"])
        story = core.new_id()
        if "template" in brief:
            info = read_along_entitlements.snapshot(db, actor["family"])
            if info["nextSource"] == "pack" and info["packRemaining"] and body.get("usePack") is not True:
                raise core.APIError(409, "pack_confirmation_required")
            if row["provider"] != "fixture":
                starts = db.execute("""SELECT COUNT(*) FROM read_along_story WHERE family=?
                                       AND created>=?""", (actor["family"], core.now() - 86400)).fetchone()[0]
                if starts >= 10:
                    raise core.APIError(429, "story_daily_limit")
        read_along_entitlements.require_story_slot(db, actor["family"], story,
            units=2 if brief["pageCount"] == 16 else 1, allow_pack=body.get("usePack") is True)
        brief["outline"] = pages
        db.execute("""INSERT INTO read_along_story(id,family,member,request,brief,provider,state,created)
            VALUES (?,?,?,?,?,?,'queued_text',?)""", (story, actor["family"], actor["member"],
            story, json.dumps(brief, ensure_ascii=False), row["provider"], core.now()))
        db.execute("UPDATE read_along_plan SET state='confirmed',story=?,pages=? WHERE id=?",
                   (story, json.dumps(pages, ensure_ascii=False), identifier))
    elif action == "archive" and state == "draft":
        pages = _plan_pages(body if "pages" in body else {"pages": json.loads(row["pages"])}, json.loads(row["brief"]))
        db.execute("UPDATE read_along_plan SET state='discarded',archived_at=?,pages=? WHERE id=?",
                   (core.now(), json.dumps(pages, ensure_ascii=False), identifier))
    elif action == "restore" and state == "discarded":
        db.execute("UPDATE read_along_plan SET state='draft',archived_at=NULL WHERE id=?", (identifier,))
    elif (action == "retry" and state == "failed") or (action == "regenerate" and state == "draft"):
        history = json.loads(row["history"])
        brief = json.loads(row["brief"])
        if action == "regenerate":
            current = _plan_pages(body if "pages" in body else {"pages": json.loads(row["pages"])}, brief)
            history = [current] + [old for old in history if old != current][:4]
            twist = _parse_twist_style(body)
            if twist is not None:
                if twist:
                    brief["twistStyle"] = twist
                else:
                    brief.pop("twistStyle", None)
        db.execute("UPDATE read_along_plan SET state='queued',brief=?,history=?,error=NULL WHERE id=?",
                   (json.dumps(brief, ensure_ascii=False, sort_keys=True), json.dumps(history), identifier))
    else:
        raise core.APIError(409, "story_state_conflict")
    return 200, _plan_json(_find_plan(db, actor, identifier))


def plan_worker(db, provider=None):
    with voice.write_transaction(db):
        now = core.now()
        db.execute("DELETE FROM read_along_plan WHERE archived_at<=?", (now - PLAN_RETENTION,))
        row = db.execute("""SELECT * FROM read_along_plan WHERE state='queued' OR (state='running' AND due<=?)
                            ORDER BY created,id LIMIT 1""", (now,)).fetchone()
        if not row:
            return False
        lease = core.new_id()
        db.execute("UPDATE read_along_plan SET state='running',lease=?,due=? WHERE id=?",
                   (lease, now + 180, row["id"]))
    try:
        if row["provider"] != os.environ.get("LEVELTALES_STORY_PROVIDER", "fixture"):
            raise core.APIError(409, "story_provider_mode_changed")
        engine = provider if provider is not None else configured_provider()
        brief = json.loads(row["brief"])
        context = dict(brief)
        if brief.get("previousStory"):
            source = _prequel(db, row, brief["previousStory"])
            context["prequel"] = {"title": source["title"], "ending": json.loads(source["pages"])[-1]}
        previous = json.loads(row["history"])
        if "template" in brief:
            prior = db.execute("""SELECT pages FROM read_along_plan WHERE member=? AND id<>? AND pages IS NOT NULL
                AND json_extract(brief,'$.template')=? ORDER BY rowid DESC LIMIT 5""",
                (row["member"], row["id"], brief["template"])).fetchall()
            prior = [json.loads(item[0]) for item in prior]
            if "idea" in brief and previous:
                context["idea"] = (brief["idea"] + len(previous)) % len(family_story.IDEAS[brief["template"]])
            context.update(previous=(previous + prior)[:5], motif=(len(previous) + len(prior)) % 6)
            if row["provider"] == "fixture":
                for i in range(6):
                    context["motif"] = (len(previous) + len(prior) + i) % 6
                    if family_story.outline(context) not in context["previous"]:
                        break
        if brief.get("moonEdition"):
            lines = family_story.moon_pages(brief)
            outline_meta = _extract_outline_meta({
                "title": family_story.MOON_TITLE,
                **family_story.outline_meta(brief),
            })
        else:
            raw_outline = engine.outline(context)
            if isinstance(raw_outline, dict):
                lines = raw_outline.get("pages") if raw_outline.get("pages") is not None else raw_outline.get("beats")
                outline_meta = _extract_outline_meta(raw_outline)
            elif isinstance(raw_outline, family_story.OutlinePages):
                lines = raw_outline
                outline_meta = _extract_outline_meta({
                    "title": raw_outline.title,
                    "parentHook": raw_outline.parent_hook,
                    "refrain": raw_outline.refrain,
                })
            else:
                lines = raw_outline
                outline_meta = {}
            if "template" in brief and not outline_meta and row["provider"] == "fixture":
                lang_key = "en" if brief["language"] == "en" else "zh"
                outline_meta = _extract_outline_meta({
                    "title": family_story.selected_idea(context)[lang_key],
                    **family_story.outline_meta(brief),
                })
        if "template" in brief and lines in previous:
            raise core.APIError(422, "outline_duplicate")
        pages = json.dumps(_plan_pages({"pages": lines}, brief), ensure_ascii=False)
        updated_brief = _strip_generated_meta(brief)
        updated_brief.update(outline_meta)
        brief_json = json.dumps(updated_brief, ensure_ascii=False, sort_keys=True)
        with voice.write_transaction(db):
            db.execute("""UPDATE read_along_plan SET state='draft',brief=?,pages=?,original_pages=?,lease=NULL,due=NULL
                          WHERE id=? AND lease=?""", (brief_json, pages, pages, row["id"], lease))
    except core.APIError as error:
        with voice.write_transaction(db):
            saved = json.loads(row["history"])
            if saved:
                db.execute("""UPDATE read_along_plan SET state='draft',pages=?,error=?,lease=NULL,due=NULL
                              WHERE id=? AND lease=?""", (json.dumps(saved[0]), error.code, row["id"], lease))
            else:
                db.execute("""UPDATE read_along_plan SET state='failed',error=?,lease=NULL,due=NULL
                              WHERE id=? AND lease=?""", (error.code, row["id"], lease))
    return True


def restart_story(db, actor, row, body):
    identifier = row["id"]
    request = body.get("requestId")
    if not isinstance(request, str) or not SUBMIT.fullmatch(request):
        raise core.APIError(422, "invalid_request_id")
    if db.execute("SELECT 1 FROM read_along_story_restart WHERE story=? AND request=?",
                  (identifier, request)).fetchone():
        return
    if row["state"] not in {"review_art", "review_text", "failed"} or row["book"] is not None:
        raise core.APIError(409, "story_state_conflict")
    if db.execute("SELECT COUNT(*) FROM read_along_story_restart WHERE story=?", (identifier,)).fetchone()[0] >= 3:
        raise core.APIError(409, "story_restart_limit")
    if row["state"] == "failed":
        read_along_entitlements.require_story_slot(db, actor["family"], row["id"])
    for clip in db.execute("SELECT asset FROM read_along_revoice WHERE story=? AND asset IS NOT NULL",
                           (identifier,)).fetchall():
        voice_store.deletion_queued(db, actor, clip["asset"], [("media", clip["asset"], None)])
    db.execute("DELETE FROM read_along_revoice WHERE story=?", (identifier,))
    db.execute("DELETE FROM read_along_redraw WHERE story=?", (identifier,))
    db.execute("DELETE FROM story_art_review WHERE story=?", (identifier,))
    db.execute("DELETE FROM read_along_art WHERE story=?", (identifier,))
    db.execute("DELETE FROM family_art_attempt WHERE story=?", (identifier,))
    db.execute("INSERT INTO read_along_story_restart VALUES (?,?)", (identifier, request))
    clean_brief = _strip_generated_meta(row["brief"])
    db.execute("""UPDATE read_along_story SET state='queued_text',brief=?,title=NULL,anchor=NULL,pages=NULL,
                  error=NULL,failed_stage=NULL,lease=NULL,due=NULL WHERE id=?""",
               (json.dumps(clean_brief, ensure_ascii=False, sort_keys=True), identifier))


def handle(db, actor, method, path, body):
    plan = PLAN_ROUTE.fullmatch(path)
    match = ROUTE.fullmatch(path)
    regen = re.fullmatch(r"/read-along/segments/([a-f0-9-]+)(?:/(listen|retry))?", path)
    archive = re.fullmatch(r"/read-along/archive/(summary/)?([0-9]{1,18})", path)
    removals = path == "/read-along/removed"
    if path == "/read-along/portraits":
        core._parent(actor)
        if not actor["adult"]:
            raise core.APIError(403, "adult_verification_required")
        return family_story.portraits(db, actor, method, body)
    if not match and not plan and not regen and not archive and not removals:
        return None
    core._parent(actor)
    if not actor["adult"]:
        raise core.APIError(403, "adult_verification_required")
    if removals:
        if method != "GET":
            raise core.APIError(404, "not_found")
        versions = db.execute("""SELECT version FROM read_along_story WHERE family=? AND member=?
                              AND state='removed'""", (actor["family"], actor["member"]))
        return 200, {"versions": [v[0] for v in versions]}
    if archive and method == "GET":
        # A stable cursor lets earlier works survive new submissions and interrupted downloads.
        cursor = int(archive[2]) or 2**63 - 1
        if archive[1]:
            # Paginate finished works only, without pulling drafts, story text or art into the list.
            rows = db.execute("""SELECT s.rowid AS cursor,s.id,s.title,s.version,s.book,s.review_key,s.brief
                FROM read_along_story s
                JOIN book b ON b.id=s.book AND b.deleted_at IS NULL
                LEFT JOIN voice_job j ON j.id=s.audio_job
                LEFT JOIN story_system_job a ON a.story=s.id
                WHERE s.member=? AND s.family=? AND s.rowid<? AND
                (s.state='ready' OR (s.state='audio' AND j.status='succeeded')
                    OR (s.state='system_audio' AND a.state='succeeded'))
                ORDER BY s.rowid DESC LIMIT 21""", (actor["member"], actor["family"], cursor)).fetchall()
            items = []
            for item in rows[:20]:
                brief = json.loads(item["brief"])
                items.append({"id": item["id"], "bookId": item["book"], "versionId": item["version"],
                              "title": item["title"], "reviewKey": item["review_key"],
                              "language": brief["language"], "pageCount": brief["pageCount"]})
            return 200, {"items": items, "next": rows[19]["cursor"] if len(rows) > 20 else None}
        rows = db.execute("""SELECT rowid AS cursor,* FROM read_along_story
            WHERE member=? AND family=? AND book IS NOT NULL AND state!='removed' AND rowid<?
            ORDER BY rowid DESC LIMIT 21""", (actor["member"], actor["family"], cursor)).fetchall()
        items = [_status(db, row) for row in rows[:20]]
        return 200, {"items": [item for item in items if item["state"] == "ready"],
                     "next": rows[19]["cursor"] if len(rows) > 20 else None}
    if archive:
        raise core.APIError(404, "not_found")
    if regen:
        return revoice_route(db, actor, method, regen)
    if plan:
        return _plan_route(db, actor, method, plan, body)
    identifier, action, page = match.groups()
    if identifier is None:
        if method == "GET":
            items = db.execute("""SELECT * FROM read_along_story WHERE family=? AND member=? AND state!='removed'
                                ORDER BY created DESC LIMIT 20""", (actor["family"], actor["member"]))
            return 200, {"items": [_status(db, item) for item in items]}
        if method != "POST":
            raise core.APIError(404, "not_found")
        if "template" in body or os.getenv("LEVELTALES_STORY_PROVIDER", "fixture") != "fixture":
            raise core.APIError(409, "outline_required")
        brief = json.dumps(_brief(body), ensure_ascii=False, sort_keys=True)
        request = body.get("requestId")
        if not isinstance(request, str) or not SUBMIT.fullmatch(request):
            raise core.APIError(422, "invalid_request_id")
        existing = db.execute("SELECT * FROM read_along_story WHERE member=? AND request=?",
                              (actor["member"], request)).fetchone()
        if existing:
            if _strip_generated_meta(existing["brief"]) != _strip_generated_meta(brief):
                raise core.APIError(409, "idempotency_conflict")
            return 200, _status(db, existing)
        identifier = core.new_id()
        read_along_entitlements.require_story_slot(db, actor["family"], identifier)
        mode = os.environ.get("LEVELTALES_STORY_PROVIDER", "fixture")
        db.execute("""INSERT INTO read_along_story(id,family,member,request,brief,provider,state,created)
                       VALUES (?,?,?,?,?,?,'queued_text',?)""",
                   (identifier, actor["family"], actor["member"], request, brief, mode, core.now()))
        return 202, _status(db, _owned(db, actor, identifier))

    row = _owned(db, actor, identifier)
    if method == "GET" and action is None:
        result = _status(db, row)
        if result["state"] == "ready":
            result["artDigests"] = [hashlib.sha256(asset[0]).hexdigest() for asset in db.execute(
                "SELECT image FROM read_along_art WHERE story=? ORDER BY page", (identifier,))]
            # A narration added after publication is not stored on the initial story job.
            # Never silently substitute another voice if the original was withdrawn.
            if not row["edition"]:
                versions = voice.list_editions(db, actor, row["version"])[1]["items"]
                if len(versions) == 1:
                    result["laterEditionId"] = versions[0]["editionId"]
        return 200, result
    if method == "GET" and action == "candidate" and page:
        candidate = db.execute("SELECT image FROM read_along_redraw WHERE story=? AND page=?",
                               (identifier, int(page))).fetchone()
        if not candidate or not candidate["image"]:
            raise core.APIError(404, "not_found")
        return 200, {"image": base64.b64encode(candidate["image"]).decode("ascii")}
    if method == "GET" and action == "art" and page:
        asset = db.execute("SELECT image FROM read_along_art WHERE story=? AND page=?", (identifier, int(page))).fetchone()
        if asset is None:
            raise core.APIError(404, "not_found")
        return 200, {"image": base64.b64encode(asset["image"]).decode("ascii")}
    if method != "POST" or not action:
        raise core.APIError(404, "not_found")
    state = row["state"]
    if action == "remove":
        _check_review(row, body)
        if body.get("confirm") is not True or _status(db, row)["state"] != "ready":
            raise core.APIError(409, "story_review_required")
        core._remove_private_book(db, actor, row["book"])
        return 200, {"removed": True}
    if action in {"edit", "redraw", "accept", "keep", "revoice"}:
        _check_review(row, body)
    if action in {"accept", "keep"} and state == "review_art" and page:
        candidate = db.execute("SELECT * FROM read_along_redraw WHERE story=? AND page=?",
                               (identifier, int(page))).fetchone()
        if not candidate or not candidate["image"]:
            raise core.APIError(409, "story_review_changed")
        if action == "accept":
            # A candidate can change continuity notes on other pages. Promote them atomically.
            db.execute("UPDATE OR REPLACE story_art_review SET candidate=0 WHERE story=? AND candidate=1", (identifier,))
            db.execute("UPDATE read_along_art SET image=? WHERE story=? AND page=?",
                       (candidate["image"], identifier, candidate["page"]))
        db.execute("DELETE FROM story_art_review WHERE story=? AND candidate=1", (identifier,))
        db.execute("DELETE FROM read_along_redraw WHERE story=?", (identifier,))
        _change_review(db, identifier)
    elif action == "approve" and state == "sample":
        _check_review(row, body)
        db.execute("UPDATE read_along_story SET state='queued_art' WHERE id=?", (identifier,))
    elif action == "discard" and row["book"] is None and state in {"sample", "review_text", "review_art", "failed"}:
        db.execute("UPDATE read_along_story SET state='discarded' WHERE id=?", (identifier,))
    elif action == "restart":
        restart_story(db, actor, row, body)
    elif action == "retryaudio" and state == "review_art":
        missing = db.execute("""SELECT * FROM read_along_revoice
            WHERE story=? AND request NOT LIKE 'plan-%' AND state='failed'""", (identifier,)).fetchall()
        db.executemany("UPDATE read_along_revoice SET state='queued',error=NULL WHERE id=?",
                       [(clip["id"],) for clip in missing if _current_segment(row, clip)])
    elif action == "revoice" and page:
        return queue_revoice(db, actor, row, int(page), body)
    elif action == "edit" and state in {"review_text", "review_art"}:
        db.execute("DELETE FROM story_art_review WHERE story=? AND candidate=1", (identifier,))
        db.execute("DELETE FROM read_along_redraw WHERE story=?", (identifier,))
        _change_review(db, identifier)
        original = json.loads(row["pages"])
        brief_data = json.loads(row["brief"])
        title, pages = _validate_text(body.get("pages"), brief_data, body.get("title", row["title"]))
        if pages != original or title != row["title"]:
            brief_data.pop("editorReview", None)
            brief_data.pop("refrain", None)
            brief_data.pop("interactionCues", None)
        template = "template" in brief_data
        keep_art = state == "review_art" and body.get("keepArt") is True and not template
        visual_actions = brief_data.get("visualActions") if isinstance(brief_data.get("visualActions"), list) else None
        if keep_art:
            for index, (before, after) in enumerate(zip(original, pages), 1):
                if before != after:
                    db.execute("INSERT OR REPLACE INTO story_art_review VALUES (?,?,0,'text_edited')",
                               (identifier, index))
                    if visual_actions and index <= len(visual_actions):
                        visual_actions[index - 1] = ""
        else:
            if template:
                changed = {n for n, (before, after) in enumerate(zip(original, pages), 1) if before != after}
                existing = {r[0] for r in db.execute("SELECT page FROM read_along_art WHERE story=?", (identifier,))}
                attempts = db.execute("SELECT COUNT(*) FROM family_art_attempt WHERE story=? AND reason='initial'",
                                      (identifier,)).fetchone()[0]
                if attempts + len(pages) - len(existing - changed) > len(pages) + EXTRA_INITIAL_ATTEMPTS:
                    raise core.APIError(429, "art_budget")
            for index, (before, after) in enumerate(zip(original, pages), 1):
                if before != after:
                    db.execute("DELETE FROM read_along_art WHERE story=? AND page=?", (identifier, index))
                    db.execute("DELETE FROM story_art_review WHERE story=? AND page=? AND candidate=0", (identifier, index))
                    if visual_actions and index <= len(visual_actions):
                        visual_actions[index - 1] = ""
        if visual_actions is not None:
            if any(visual_actions):
                brief_data["visualActions"] = visual_actions
            else:
                brief_data.pop("visualActions", None)
        next_state = state if keep_art else "review_text"
        if keep_art and row["provider"] != "fixture" and "editorReview" not in brief_data:
            next_state = "queued_art"  # Recheck locked text even when no new image is needed.
        db.execute("UPDATE read_along_story SET state=?,title=?,pages=?,brief=? WHERE id=?",
                   (next_state, title, json.dumps(pages, ensure_ascii=False),
                    json.dumps(brief_data, ensure_ascii=False), identifier))
    elif action == "illustrate" and state == "review_text":
        db.execute("UPDATE read_along_story SET state='queued_art' WHERE id=?", (identifier,))
    elif action == "redraw" and state == "review_art" and page and 1 <= int(page) <= len(json.loads(row["pages"])):
        if db.execute("SELECT 1 FROM read_along_redraw WHERE story=?", (identifier,)).fetchone():
            raise core.APIError(409, "story_choose_art")
        if "template" in json.loads(row["brief"]) and db.execute(
                "SELECT COUNT(*) FROM family_art_attempt WHERE story=? AND reason='manual'", (identifier,)).fetchone()[0] >= MANUAL_LIMIT:
            raise core.APIError(429, "art_budget")
        focus = body.get("focus")
        if focus not in (None, "identity", "hat", "clothes", "shoes", "companion", "scene"):
            raise core.APIError(422, "invalid_art_focus")
        db.execute("INSERT INTO read_along_redraw(story,page,focus) VALUES (?,?,?)", (identifier, int(page), focus))
        _change_review(db, identifier)
        db.execute("UPDATE read_along_story SET state='queued_art' WHERE id=?", (identifier,))
    elif action == "retry" and state == "failed":
        read_along_entitlements.require_story_slot(db, actor["family"], row["id"])
        db.execute("UPDATE read_along_story SET state=?,error=NULL,failed_stage=NULL WHERE id=?",
                   (row["failed_stage"], identifier))
    elif action == "publish":
        _publish(db, actor, row, body)
    else:
        raise core.APIError(409, "story_state_conflict")
    return 200, _status(db, _owned(db, actor, identifier))


def _segment_text(story, page, segment):
    pages = json.loads(story["pages"]) if story["pages"] else []
    if not 1 <= page <= len(pages):
        raise core.APIError(422, "invalid_story_segment")
    parts = voice.split_sentences(pages[page - 1])
    if not 0 <= segment < len(parts):
        raise core.APIError(422, "invalid_story_segment")
    return parts[segment]


def _current_segment(story, clip):
    try:
        return _segment_text(story, clip["page"], clip["segment"]) == clip["text"]
    except core.APIError:
        return False


def queue_revoice(db, actor, story, page, body):
    if story["state"] not in {"review_art", "review_text"}:
        raise core.APIError(409, "story_review_required")
    request, segment, revision = body.get("requestId"), body.get("segment"), body.get("voiceRevisionId")
    if not isinstance(request, str) or not SUBMIT.fullmatch(request) or type(segment) is not int or not isinstance(revision, str):
        raise core.APIError(422, "invalid_story_segment")
    text = _segment_text(story, page, segment)
    speaker = voice.active_revision(db, revision, actor["family"])
    existing = db.execute("SELECT * FROM read_along_revoice WHERE story=? AND request=?",
                          (story["id"], request)).fetchone()
    if existing:
        if (existing["page"], existing["segment"], existing["revision"], existing["text"]) != (page, segment, revision, text):
            raise core.APIError(409, "idempotency_conflict")
        return 200, _revoice_json(existing)
    cached = db.execute("""SELECT r.* FROM read_along_revoice r LEFT JOIN voice_media m ON m.id=r.asset
        WHERE r.story=? AND r.page=? AND r.segment=? AND r.revision=? AND r.epoch=? AND r.text=?
          AND (r.state IN ('queued','running') OR (r.state='succeeded' AND m.deleted_at IS NULL AND m.expires_at>?))
        ORDER BY r.created DESC, r.rowid DESC LIMIT 1""",
        (story["id"], page, segment, revision, speaker["epoch"], text, core.now())).fetchone()
    if cached:
        return 200, _revoice_json(cached)
    read_along_entitlements.charge_audio_redo(db, actor["family"], story["id"], "segment:" + request)
    count = db.execute("SELECT COUNT(*) FROM read_along_revoice WHERE story=?", (story["id"],)).fetchone()[0]
    if count >= 48:
        raise core.APIError(429, "story_segment_limit")
    identifier = core.new_id()
    db.execute("""INSERT INTO read_along_revoice(id,story,family,member,page,segment,text,revision,epoch,request,state,created)
        VALUES (?,?,?,?,?,?,?,?,?,?,'queued',?)""", (identifier, story["id"], actor["family"], actor["member"], page,
        segment, text, revision, speaker["epoch"], request, core.now()))
    return 202, {"id": identifier, "state": "queued"}


def _revoice_json(row):
    return {"id": row["id"], "state": row["state"], "error": row["error"]}


def revoice_access(db, actor, row):
    if row is None or row["family"] != actor["family"] or row["member"] != actor["member"]:
        raise core.APIError(404, "not_found")
    story = _owned(db, actor, row["story"])
    if _segment_text(story, row["page"], row["segment"]) != row["text"]:
        raise core.APIError(409, "story_segment_changed")
    return story, voice.active_revision(db, row["revision"], actor["family"], row["epoch"])


def revoice_route(db, actor, method, match):
    identifier, action = match.groups()
    row = db.execute("SELECT * FROM read_along_revoice WHERE id=?", (identifier,)).fetchone()
    revoice_access(db, actor, row)
    if method == "GET" and action is None:
        return 200, _revoice_json(row)
    if method == "GET" and action == "listen" and row["state"] == "succeeded":
        return 200, voice_store.read_media(db, row["asset"], actor["family"])
    if method == "POST" and action == "retry" and row["state"] == "failed":
        db.execute("UPDATE read_along_revoice SET state='queued',error=NULL WHERE id=?", (identifier,))
        return 200, {"id": identifier, "state": "queued"}
    raise core.APIError(409, "story_state_conflict")


def revoice_worker(db, provider=None):
    with voice.write_transaction(db):
        db.execute("DELETE FROM read_along_revoice WHERE created<=?", (core.now() - 24 * 60 * 60,))
        db.execute("""UPDATE read_along_revoice SET state='superseded',lease=NULL
            WHERE request LIKE 'plan-%' AND state IN ('queued','running','failed')""")
        row = db.execute("""SELECT * FROM read_along_revoice WHERE state='queued'
            OR (state='running' AND due<=?) ORDER BY created,id LIMIT 1""", (core.now(),)).fetchone()
        if not row:
            return False
        lease = core.new_id()
        db.execute("UPDATE read_along_revoice SET state='running',lease=?,due=? WHERE id=?",
                   (lease, core.now()+180, row["id"]))
    try:
        actor = voice_store.member_actor(db, row["family"], row["member"])
        voice.require_adult(actor, ("parent",))
        story, speaker = revoice_access(db, actor, row)
        engine = voice._provider_for(provider, speaker["provider_name"])
        brief = json.loads(story["brief"])
        locale = "en-US" if brief["language"] == "en" else "zh-CN"
        audio = voice.synthesize_with_tracking(db, engine, speaker, speaker["speaker_ref"], row["text"], locale)
        duration = quality_check(audio, min_seconds=0.1, max_seconds=120)
        with voice.write_transaction(db):
            held = db.execute("SELECT * FROM read_along_revoice WHERE id=? AND lease=?", (row["id"], lease)).fetchone()
            if held:
                actor = voice_store.member_actor(db, row["family"], row["member"])
                voice.require_adult(actor, ("parent",))
                revoice_access(db, actor, held)
                asset = voice_store.store_media(db, actor, "preview", audio, round(duration * 1000),
                                                expires_at=core.now() + 30 * 60)
                db.execute("UPDATE read_along_revoice SET state='succeeded',asset=?,lease=NULL WHERE id=?",
                           (asset, row["id"]))
                if not row["request"].startswith("plan-"):
                    db.execute("""UPDATE read_along_revoice SET state='superseded'
                        WHERE story=? AND page=? AND segment=? AND text=? AND revision=?
                        AND request LIKE 'plan-%' AND state='failed'""",
                               (row["story"], row["page"], row["segment"], row["text"], row["revision"]))
    except (core.APIError, ProviderError) as error:
        with voice.write_transaction(db):
            db.execute("""UPDATE read_along_revoice SET state='failed',error=?,lease=NULL
                          WHERE id=? AND lease=?""", (error.code, row["id"], lease))
    return True


def remove_finished(db, actor, book):
    row = db.execute("SELECT * FROM read_along_story WHERE book=?", (book,)).fetchone()
    if not row:
        return
    if row["member"] != actor["member"] or row["family"] != actor["family"]:
        raise core.APIError(404, "not_found")
    if _status(db, row)["state"] != "ready":
        raise core.APIError(409, "story_state_conflict")
    story = row["id"]
    for clip in db.execute("SELECT asset FROM read_along_revoice WHERE story=? AND asset IS NOT NULL", (story,)):
        voice_store.deletion_queued(db, actor, clip["asset"], [("media", clip["asset"], None)])
    for table in ("read_along_plan", "read_along_revoice", "read_along_art", "read_along_redraw", "story_system_job"):
        db.execute(f"DELETE FROM {table} WHERE story=?", (story,))
    db.execute("""DELETE FROM story_system_clip WHERE member=? AND NOT EXISTS (
        SELECT 1 FROM story_system_page p WHERE p.member=story_system_clip.member
        AND p.cache_key=story_system_clip.cache_key)""", (row["member"],))
    # A tombstone prevents stale restores and preserves consumption without keeping the story.
    db.execute("""UPDATE read_along_story SET state='removed',brief='{}',pages=NULL,title=NULL,
               anchor=NULL,review_key=NULL,hash=NULL,edition=NULL,audio_job=NULL WHERE id=?""", (story,))


def erase_member(db, member):
    for row in db.execute("SELECT family, asset FROM read_along_revoice WHERE member=? AND asset IS NOT NULL", (member,)).fetchall():
        voice_store.deletion_queued(db, {"family": row["family"], "member": member},
                                    row["asset"], [("media", row["asset"], None)])
    db.execute("DELETE FROM read_along_revoice WHERE member=?", (member,))
    db.execute("DELETE FROM family_portrait WHERE member=?", (member,))
    db.execute("DELETE FROM read_along_plan WHERE member=?", (member,))
    db.execute("DELETE FROM read_along_story WHERE member=?", (member,))
    db.execute("DELETE FROM story_system_clip WHERE member=?", (member,))
    db.execute("DELETE FROM story_system_claim WHERE member=?", (member,))


def _parse_sheet_result(result, page_count):
    if isinstance(result, dict):
        reason = str(result.get("reason") or result.get("result") or "continuity")
        raw_pages = result.get("badPages")
        if isinstance(raw_pages, list):
            bad = sorted({p for p in raw_pages if type(p) is int and 1 <= p <= page_count})
            return reason, bad
        return reason, []
    if isinstance(result, str) and ":pages:" in result:
        reason, raw_pages = result.split(":pages:", 1)
        bad = []
        for token in raw_pages.split(","):
            token = token.strip()
            if token.isdigit():
                num = int(token)
                if 1 <= num <= page_count:
                    bad.append(num)
        return reason, sorted(set(bad))
    return result, []


def _illustrate(db, row, engine, brief, pages, index, redraw, lease):
    def reference():
        if brief.get("portraitID"):
            return family_story.portrait(db, row, brief["portraitID"])["image"]
        return family_story.story_reference(brief)
    visual_actions = brief.get("visualActions") if isinstance(brief.get("visualActions"), list) else []

    def page_visual(page_no):
        if 1 <= page_no <= len(visual_actions) and isinstance(visual_actions[page_no - 1], str):
            return visual_actions[page_no - 1].strip() or None
        return None

    scene = family_story.scene(brief, index, pages, visual_action=page_visual(index))
    correction = "identity and action"
    first = db.execute("SELECT image FROM read_along_art WHERE story=? AND page=1",
                       (row["id"],)).fetchone() if index > 1 else None
    source = None
    if redraw and redraw["focus"]:
        correction = redraw["focus"]
        source = db.execute("SELECT image FROM read_along_art WHERE story=? AND page=?",
                            (row["id"], index)).fetchone()[0]
    for attempt in range(2):
        with voice.write_transaction(db):
            if not db.execute("SELECT 1 FROM read_along_story WHERE id=? AND lease=?",
                              (row["id"], lease)).fetchone():
                raise core.APIError(409, "story_review_changed")
            counts = Counter(r[0] for r in db.execute(
                "SELECT reason FROM family_art_attempt WHERE story=?", (row["id"],)))
            reason = "repair" if attempt else ("manual" if redraw else "initial")
            limits = {"initial": len(pages) + EXTRA_INITIAL_ATTEMPTS,
                      "repair": _repair_limit(len(pages)), "manual": MANUAL_LIMIT}
            if counts[reason] >= limits[reason]:
                raise core.APIError(429, "art_budget")
            db.execute("INSERT INTO family_art_attempt VALUES (?,?,?,?)", (row["id"], index, reason, core.now()))
            family_story.reserve_estimate(db, row, "illustration", index)
        image = engine.illustrate(reference(), scene, correction, original=source,
                                  sample=first["image"] if first else None)
        if not valid_image(image):
            raise core.APIError(502, "invalid_story_image")
        family_story.checked(image)
        with voice.write_transaction(db):
            family_story.reserve_estimate(db, row, "inspection", index)
        result = engine.inspect(reference(), image, scene)
        if result == "unsafe":
            raise core.APIError(422, "art_unsafe")
        note = ""
        if result in ("note:emotion", "note:outfit", "note:prop", "note:expression", "note:detail"):
            note = result[5:]
            result = "pass"
        if result == "pass" and not db.execute(
                "SELECT 1 FROM read_along_art WHERE story=? AND page!=? AND image=?",
                (row["id"], index, image)).fetchone():
            batch = dict(db.execute("SELECT page,image FROM read_along_art WHERE story=?", (row["id"],)))
            batch[index] = image
            if len(batch) == len(pages):
                def inspect_sheet():
                    sheet = family_story.contact_sheet([batch[n] for n in sorted(batch)])
                    panels = [json.loads(family_story.scene(brief, n, pages, visual_action=page_visual(n))) for n in sorted(batch)]
                    criteria = json.dumps({
                        "review": "Check every panel in reading order, four per row. Same child identity, "
                                  "consistent companion when present, scene-appropriate clothing, "
                                  "scene continuity, no repeated panels, no text, and safety.",
                        "lockedAppearance": family_story.appearance(brief),
                        "plushPresence": "required" if any(p["plushPresence"] == "required" for p in panels) else "none",
                        "panels": [{k: p[k] for k in ("page", "requiredScene", "storyText", "interactionCue", "plushPresence", "cast", "shot", "avoid", "setting", "continuity") if k in p} for p in panels],
                    }, ensure_ascii=False)
                    with voice.write_transaction(db):
                        family_story.reserve_estimate(db, row, "inspection", 0)
                    return engine.inspect(reference(), sheet, criteria)

                sheet_result = inspect_sheet()
                if sheet_result == "unsafe":
                    raise core.APIError(422, "art_unsafe")
                if sheet_result != "pass":
                    sheet_reason, bad_pages = _parse_sheet_result(sheet_result, len(pages))
                    if not bad_pages:
                        raise core.APIError(422, "art_check")
                    repaired_pages = {}
                    if not redraw:
                        target = bad_pages[0]
                        with voice.write_transaction(db):
                            if not db.execute("SELECT 1 FROM read_along_story WHERE id=? AND lease=?",
                                              (row["id"], lease)).fetchone():
                                raise core.APIError(409, "story_review_changed")
                            counts = Counter(r[0] for r in db.execute(
                                "SELECT reason FROM family_art_attempt WHERE story=?", (row["id"],)))
                            can_repair = counts["repair"] < _repair_limit(len(pages))
                            if can_repair:
                                try:
                                    family_story.reserve_estimate(db, row, "illustration", target)
                                except core.APIError as err:
                                    if err.code != "art_budget":
                                        raise
                                    can_repair = False
                                else:
                                    db.execute("INSERT INTO family_art_attempt VALUES (?,?,?,?)",
                                               (row["id"], target, "repair", core.now()))
                        if can_repair:
                            target_scene = family_story.scene(brief, target, pages, visual_action=page_visual(target))
                            target_sample = first["image"] if target > 1 and first else None
                            repair_focus = sheet_reason if sheet_reason in (
                                "style", "scene", "identity", "companion", "anatomy", "continuity", "action"
                            ) else "continuity"
                            repaired = engine.illustrate(reference(), target_scene, repair_focus,
                                                         original=batch[target], sample=target_sample)
                            if not valid_image(repaired):
                                raise core.APIError(502, "invalid_story_image")
                            family_story.checked(repaired)
                            with voice.write_transaction(db):
                                family_story.reserve_estimate(db, row, "inspection", target)
                            target_result = engine.inspect(reference(), repaired, target_scene)
                            if target_result == "unsafe":
                                raise core.APIError(422, "art_unsafe")
                            target_note = ""
                            if target_result in ("note:emotion", "note:outfit", "note:prop", "note:expression", "note:detail"):
                                target_note = target_result[5:]
                                target_result = "pass"
                            if target_result == "pass" and not any(
                                    p != target and img == repaired for p, img in batch.items()):
                                batch[target] = repaired
                                if target == index:
                                    image, note = repaired, target_note
                                else:
                                    repaired_pages[target] = (repaired, target_note)
                                recheck = inspect_sheet()
                                if recheck == "unsafe":
                                    raise core.APIError(422, "art_unsafe")
                                if recheck == "pass":
                                    return image, note, repaired_pages, {}
                                _, recheck_bad = _parse_sheet_result(recheck, len(pages))
                                if recheck_bad:
                                    bad_pages = recheck_bad
                                else:
                                    bad_pages = [p for p in bad_pages if p != target] or [target]
                    sheet_notes = {}
                    for bad_page in bad_pages:
                        if bad_page == index:
                            note = "continuity"
                        else:
                            sheet_notes[bad_page] = "continuity"
                    return image, note, repaired_pages, sheet_notes
            return image, note, {}, {}
        source = image if result in ("companion", "identity", "anatomy", "continuity") else None
        correction = result if result in ("style", "scene", "identity", "companion", "anatomy", "continuity", "action") else "distinct page composition"
    raise core.APIError(422, "art_check")


def _editorial_pass(db, row, lease, engine, brief, title, texts, meta, *, locked=False):
    if row["provider"] == "fixture":
        return {"mode": "local", "revisedPages": []}

    def review(read_only):
        # Reserve before dispatch, outside the model call. A lost worker cannot spend again.
        with voice.write_transaction(db):
            if not db.execute("SELECT 1 FROM read_along_story WHERE id=? AND lease=?",
                              (row["id"], lease)).fetchone():
                raise core.APIError(409, "story_state_conflict")
            family_story.reserve_estimate(db, row, "editing", 0)
        return story_editor.assess(engine, brief, title, texts, meta, read_only)

    changed = review(locked)
    if changed:
        _, validated = _validate_text(texts, brief, title)
        texts[:] = validated
        clean = _extract_story_meta(meta, len(texts))
        meta.clear()
        meta.update(clean)
        review(True)
    return {"mode": "ai", "revisedPages": changed}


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
                   (state, lease, now + 1200, identifier))
        redraw = db.execute("SELECT page,focus FROM read_along_redraw WHERE story=?", (identifier,)).fetchone()
        if not writing:
            pages = json.loads(row["pages"])
            index = redraw["page"] if redraw else next((n for n in range(1, len(pages) + 1) if db.execute(
                "SELECT 1 FROM read_along_art WHERE story=? AND page=?", (identifier, n)).fetchone() is None), None)
    try:
        if row["provider"] != os.environ.get("LEVELTALES_STORY_PROVIDER", "fixture"):
            raise core.APIError(409, "story_provider_mode_changed")
        engine = provider if provider is not None else configured_provider()
        brief = json.loads(row["brief"])
        if writing:
            if "template" in brief:
                with voice.write_transaction(db):
                    if db.execute("SELECT COUNT(*) FROM family_art_attempt WHERE story=? AND reason='text'",
                                  (identifier,)).fetchone()[0] >= 4:
                        raise core.APIError(429, "art_budget")
                    db.execute("INSERT INTO family_art_attempt VALUES (?,?,?,?)", (identifier, 0, "text", core.now()))
                    family_story.reserve_estimate(db, row, "writing", 0)
            if brief.get("moonEdition"):
                raw = dict(title=family_story.MOON_TITLE, pages=brief["outline"], anchor="Moon story")
            else:
                raw = engine.write(brief)
            if not isinstance(raw, dict):
                raise core.APIError(422, "invalid_story_format")
            raw = normalize_written_story(raw)
            chosen_title = _choose_story_title(raw.get("title"), brief)
            title, texts = _validate_text(raw.get("pages"), brief, chosen_title)
            anchor = core._string(raw, "anchor", 280)
            core._safety(anchor)
            story_meta = _extract_story_meta(raw, len(texts))
            if "refrain" not in story_meta:
                outline_refrain = brief.get("refrain")
                if isinstance(outline_refrain, str) and outline_refrain.strip():
                    clean_refrain = outline_refrain.strip()[:120]
                    core._safety(clean_refrain)
                    _check_family_language([clean_refrain])
                    story_meta["refrain"] = clean_refrain
            story_meta["editorReview"] = _editorial_pass(
                db, row, lease, engine, brief, title, texts, story_meta, locked=bool(brief.get("moonEdition")))
            updated_brief = _strip_generated_meta(brief)
            updated_brief.update(story_meta)
        else:
            if "editorReview" not in brief:
                # Edited pages and pre-upgrade jobs are checked verbatim, never silently rewritten.
                brief["editorReview"] = _editorial_pass(
                    db, row, lease, engine, brief, row["title"], pages,
                    _extract_story_meta(brief, len(pages)), locked=True)
                with voice.write_transaction(db):
                    if not db.execute("UPDATE read_along_story SET brief=? WHERE id=? AND lease=?",
                                      (json.dumps(brief, ensure_ascii=False), identifier, lease)).rowcount:
                        return True
        if not writing and index is not None:
            repaired_pages, sheet_notes = {}, {}
            if "template" in brief:
                image, note, repaired_pages, sheet_notes = _illustrate(db, row, engine, brief, pages, index, redraw, lease)
            else:
                image = engine.draw(row["anchor"], pages[index - 1])
            if not valid_image(image):
                raise core.APIError(502, "invalid_story_image", retryable=True)

        with voice.write_transaction(db):
            held = db.execute("SELECT 1 FROM read_along_story WHERE id=? AND lease=?", (identifier, lease)).fetchone()
            if held:
                _change_review(db, identifier)
                if not writing and index is not None and "template" in brief:
                    for target_page, (target_img, target_note) in repaired_pages.items():
                        db.execute("INSERT OR REPLACE INTO read_along_art VALUES (?,?,?)",
                                   (identifier, target_page, target_img))
                        db.execute("INSERT OR REPLACE INTO story_art_review VALUES (?,?,0,?)",
                                   (identifier, target_page, target_note))
                    db.execute("INSERT OR REPLACE INTO story_art_review VALUES (?,?,?,?)",
                               (identifier, index, int(bool(redraw)), note))
                    for flagged_page, flagged_note in sheet_notes.items():
                        db.execute("INSERT OR REPLACE INTO story_art_review VALUES (?,?,?,?)",
                                   (identifier, flagged_page, int(bool(redraw)), flagged_note))
                if writing:
                    db.execute("""UPDATE read_along_story SET state=?,brief=?,title=?,pages=?,anchor=?,
                                  lease=NULL,due=NULL WHERE id=?""",
                               ("queued_art" if brief.get("outline") else "review_text",
                                json.dumps(updated_brief, ensure_ascii=False, sort_keys=True),
                                title, json.dumps(texts, ensure_ascii=False), anchor, identifier))
                elif redraw:
                    db.execute("UPDATE read_along_redraw SET image=? WHERE story=?", (image, identifier))
                    db.execute("UPDATE read_along_story SET state='review_art',error=NULL,lease=NULL,due=NULL WHERE id=?", (identifier,))
                elif index is None:
                    db.execute("UPDATE read_along_story SET state='review_art',lease=NULL,due=NULL WHERE id=?", (identifier,))
                else:
                    db.execute("INSERT INTO read_along_art VALUES (?,?,?)", (identifier, index, image))
                    complete = db.execute("SELECT COUNT(*) FROM read_along_art WHERE story=?", (identifier,)).fetchone()[0]
                    db.execute("UPDATE read_along_story SET state=?,lease=NULL,due=NULL WHERE id=?",
                               ("sample" if complete == 1 and "template" in brief else
                                "review_art" if complete == len(pages) else "queued_art", identifier))
    except core.APIError as error:
        with voice.write_transaction(db):
            if redraw:
                changed = db.execute("""UPDATE read_along_story SET state='review_art',error='redraw_failed',
                    lease=NULL,due=NULL WHERE id=? AND lease=?""", (identifier, lease)).rowcount
                if changed:
                    db.execute("DELETE FROM read_along_redraw WHERE story=?", (identifier,))
                return True
            db.execute("""UPDATE read_along_story SET state='failed',error=?,failed_stage=?,lease=NULL,due=NULL
                          WHERE id=? AND lease=?""",
                       (error.code, "queued_text" if writing else "queued_art", identifier, lease))
    return True


def valid_image(image):
    return isinstance(image, bytes) and len(image) <= MAX_IMAGE and (
        image.startswith(b"\x89PNG\r\n\x1a\n") or image.startswith(b"\xff\xd8")
    )
