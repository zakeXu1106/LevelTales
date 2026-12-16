"""Private system narration for final, approved generated stories."""
import hashlib
import json
import os
import re

from . import core, read_along_narration as narration, voice, voice_store, voice_roles
from .provider import ProviderError
from .provider_cosy import MODELS, _DashScopeTransport

SCHEMA = """
CREATE TABLE IF NOT EXISTS story_system_job (
    story TEXT PRIMARY KEY REFERENCES read_along_story(id) ON DELETE CASCADE,
    state TEXT NOT NULL, model TEXT NOT NULL, speaker TEXT NOT NULL, locale TEXT NOT NULL,
    lease TEXT, due INTEGER, error TEXT, attempts INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS story_system_route (
    story TEXT PRIMARY KEY REFERENCES story_system_job(story) ON DELETE CASCADE,
    selection TEXT NOT NULL, emotion TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS story_system_clip (
    member TEXT NOT NULL, cache_key TEXT NOT NULL,
    starts TEXT NOT NULL, seconds REAL NOT NULL, checksum TEXT NOT NULL, audio BLOB NOT NULL,
    PRIMARY KEY(member,cache_key)
);
CREATE TABLE IF NOT EXISTS story_system_claim (
    member TEXT NOT NULL, cache_key TEXT NOT NULL, lease TEXT NOT NULL, due INTEGER NOT NULL,
    PRIMARY KEY(member,cache_key)
);
CREATE TABLE IF NOT EXISTS story_system_page (
    story TEXT NOT NULL REFERENCES story_system_job(story) ON DELETE CASCADE,
    number INTEGER NOT NULL, member TEXT NOT NULL, cache_key TEXT NOT NULL,
    PRIMARY KEY(story,number), FOREIGN KEY(member,cache_key) REFERENCES story_system_clip(member,cache_key)
);
"""
ROUTE = re.compile(r"/read-along/story-narration/([0-9a-f-]{36})/(manifest|[1-9][0-9]?)")


def enabled():
    return os.getenv("LEVELTALES_SYSTEM_STORY_NARRATION") == "cosyvoice"


def enqueue(db, story, variant=None):
    locale = "en-US" if json.loads(story["brief"])["language"] == "en" else "zh-CN"
    model = os.getenv("LEVELTALES_DEVICE_NARRATION_MODEL", narration.DEFAULT_MODEL)
    language = "EN" if locale == "en-US" else "ZH"
    speaker = os.getenv(f"LEVELTALES_DEVICE_NARRATION_{language}_VOICE", narration.DEFAULT_VOICE)
    selection = None
    if variant is not None:
        if not isinstance(variant, str):
            raise core.APIError(422, "invalid_voice_variant")
        try:
            selection = voice_roles.variant(voice_roles.registry(), variant, language.lower())
        except (ValueError, KeyError, OSError):
            raise core.APIError(422, "invalid_voice_variant") from None
        model, speaker = selection["model"], selection["voice_id"]
    if model not in MODELS or not re.fullmatch(r"[a-zA-Z][a-zA-Z0-9_-]{2,48}", speaker):
        raise core.APIError(503, "system_narration_unconfigured")
    db.execute("INSERT INTO story_system_job(story,state,model,speaker,locale) VALUES (?,'queued',?,?,?)",
               (story["id"], model, speaker, locale))
    if selection:
        _, emotion = voice_roles.theme_metadata(json.loads(story["brief"])["theme"])
        db.execute("INSERT INTO story_system_route VALUES (?,?,?)", (story["id"], json.dumps(selection), emotion))


def worker(db, transport=None):
    with voice.write_transaction(db):
        row = db.execute("""SELECT j.*,s.family,s.member,s.pages,s.version,s.book,r.selection,r.emotion FROM story_system_job j
            LEFT JOIN story_system_route r ON j.story=r.story
            JOIN read_along_story s ON s.id=j.story
            WHERE j.state IN ('queued','running') AND COALESCE(j.due,0) <= ?
            ORDER BY s.created, j.story LIMIT 1""", (core.now(),)).fetchone()
        if not row:
            return False
        lease = core.new_id()
        db.execute("UPDATE story_system_job SET state='running',lease=?,due=? WHERE story=?",
                   (lease, core.now()+7200, row["story"]))
    cache_key = None
    try:
        actor = voice_store.member_actor(db, row["family"], row["member"])
        core.check_version(db, actor, row["version"], require_approval=True, for_audio=True)
        pages = json.loads(row["pages"])
        done = {entry[0] for entry in db.execute("SELECT number FROM story_system_page WHERE story=?", (row["story"],))}
        number = next((i for i in range(1, len(pages)+1) if i not in done), None)
        if number is not None:
            text = pages[number-1]
            cache_key = voice_store.stable_digest([text, row["model"], row["speaker"], row["locale"], 1,
                                                   narration.PAGE_RECIPE])
            selection = json.loads(row["selection"]) if row["selection"] else None
            if selection:
                cache_key = voice_roles.cache_key(row["book"], f"p{number}", text, selection, row["emotion"], row["locale"])
            with voice.write_transaction(db):
                cached = db.execute("SELECT 1 FROM story_system_clip WHERE member=? AND cache_key=?",
                                    (row["member"], cache_key)).fetchone()
                if not cached:
                    db.execute("DELETE FROM story_system_claim WHERE due <= ?", (core.now(),))
                    acquired = db.execute("INSERT OR IGNORE INTO story_system_claim VALUES (?,?,?,?)",
                                          (row["member"], cache_key, lease, core.now()+7200)).rowcount == 1
                    if not acquired:
                        db.execute("UPDATE story_system_job SET state='queued',lease=NULL,due=? WHERE story=? AND lease=?",
                                   (core.now()+5, row["story"], lease))
                        return True
            if not cached:
                key = os.getenv("DASHSCOPE_API_KEY")
                if transport is None and (not enabled() or not key):
                    raise ProviderError("system_narration_unconfigured")
                engine = transport if transport is not None else _DashScopeTransport(key)
                if selection:
                    if transport is None:
                        registry = voice_roles.registry()
                        if registry.get("reviewed") is not True or selection != voice_roles.variant(
                                registry, selection["key"], row["locale"][:2]):
                            raise ProviderError("system_narration_unconfigured")
                    audio, starts, seconds = narration.render_whole_page(engine, selection, row["locale"], [text])
                else:
                    audio, starts, seconds = narration.render_page(engine, row["model"], row["speaker"],
                                                                   row["locale"], voice.split_sentences(text))
            with voice.write_transaction(db):
                if not db.execute("SELECT 1 FROM story_system_job WHERE story=? AND lease=?", (row["story"], lease)).fetchone():
                    return True
                actor = voice_store.member_actor(db, row["family"], row["member"])
                core.check_version(db, actor, row["version"], require_approval=True, for_audio=True)
                if not cached:
                    db.execute("INSERT OR IGNORE INTO story_system_clip VALUES (?,?,?,?,?,?)",
                               (row["member"],cache_key,json.dumps(starts),seconds,hashlib.sha256(audio).hexdigest(),audio))
                db.execute("INSERT INTO story_system_page VALUES (?,?,?,?)",
                           (row["story"], number, row["member"], cache_key))
                db.execute("UPDATE story_system_job SET state=?,lease=NULL,due=NULL WHERE story=?",
                           ("succeeded" if len(done)+1 == len(pages) else "queued", row["story"]))
    except (core.APIError, ProviderError, ValueError, OSError, KeyError) as error:
        with voice.write_transaction(db):
            db.execute("UPDATE story_system_job SET state='failed',error=?,lease=NULL WHERE story=? AND lease=?",
                       (getattr(error, "code", "system_narration_invalid"), row["story"], lease))
    finally:
        if cache_key is not None:
            with voice.write_transaction(db):
                db.execute("DELETE FROM story_system_claim WHERE member=? AND cache_key=? AND lease=?",
                           (row["member"], cache_key, lease))
    return True


def handle(db, actor, method, path, query):
    match = ROUTE.fullmatch(path) if method == "GET" else None
    if not match:
        return None
    revision, tail = match.groups()
    row = db.execute("""SELECT j.* FROM story_system_job j JOIN read_along_story s ON s.id=j.story
        WHERE s.family=? AND s.version=? AND j.state='succeeded'""", (actor["family"], revision)).fetchone()
    if not row:
        raise core.APIError(404, "device_narration_unavailable")
    core.check_version(db, actor, revision, require_approval=True, for_audio=True)
    entries = db.execute("""SELECT p.number, c.starts, c.seconds, c.checksum FROM story_system_page p
        JOIN story_system_clip c USING (member,cache_key) WHERE p.story=? ORDER BY p.number""", (row["story"],)).fetchall()
    pages = [{"number": item["number"], "starts": json.loads(item["starts"]),
              "seconds": item["seconds"], "sha256": item["checksum"]} for item in entries]
    release = voice_store.stable_digest([revision, row["model"], row["speaker"], pages])
    if tail == "manifest" and not query:
        route = db.execute("SELECT selection FROM story_system_route WHERE story=?", (row["story"],)).fetchone()
        extra = {"variant": json.loads(route[0])["key"], "pageOnly": True} if route else {}
        return 200, {**extra, "versionId": revision, "provider": "cosyvoice", "model": row["model"],
                     "voice": row["speaker"], "locale": row["locale"], "releaseId": release, "pages": pages}
    if tail.isdecimal() and query == {"release": release}:
        clip = db.execute("""SELECT c.audio FROM story_system_page p JOIN story_system_clip c USING (member,cache_key)
            WHERE p.story=? AND p.number=?""", (row["story"], int(tail))).fetchone()
        if clip:
            return 200, clip["audio"]
    raise core.APIError(404, "device_narration_unavailable")
