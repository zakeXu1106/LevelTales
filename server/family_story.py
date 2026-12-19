"""Reviewed templates and versioned references shared with the iOS bundle."""
import json
import os
from pathlib import Path
from . import core

ROOT = Path(__file__).resolve().parents[1] / "LevelTales/ReadAlongMedia/Family"
SCENES = {item["id"]: item for item in json.loads((ROOT / "stories.json").read_text())}
LOOKS = ("short dark hair, orange shirt", "brown twin buns, teal shirt", "dark curls, purple shirt")
STYLE = ("Original warm matte 3D clay miniature picture book, soft tactile felt grain, rounded "
         "features, soft bounce lighting. Landscape composition, full bleed, no text, no collage. "
         "Keep identity, face, hair, skin tone and proportions of the reference child. "
         "Follow the scene, not the reference pose. Do not add absent characters.")


def configure(options, body):
    key = body.get("template")
    if key is None and os.getenv("LEVELTALES_STORY_PROVIDER", "fixture") == "fixture":
        return options
    kid = body.get("portrait")
    if (not isinstance(key, str) or key not in SCENES or type(kid) != int
            or kid not in range(len(LOOKS)) or options["pageCount"] != 8):
        raise core.APIError(422, "invalid_family_template")
    options.update(template=key, portrait=kid, theme=SCENES[key]["title"], referenceVersion=1)
    return options


def outline(brief):
    english = brief["language"] == "en"
    name = brief.get("character") or ("Sunny" if english else "小芽")
    lines = SCENES[brief["template"]]["english" if english else "chinese"]
    return [line.replace("@", name) for line in lines]


def reference(brief):
    if brief["referenceVersion"] != 1:
        raise core.APIError(409, "reference_version")
    return (ROOT / f'kid{brief["portrait"]}-0.jpg').read_bytes()


def scene(brief, page, pages):
    rule = ""
    if brief["template"] == "trip" and page >= 5:
        rule = "Father is away. Never show him in this room, even if mentioned."
    return json.dumps({"look": "match reference" if brief.get("portraitID") else LOOKS[brief["portrait"]], "page": page, "requiredScene": pages[page-1],
                       "rule": rule, "previousContextOnly": pages[page-2] if page > 1 else ""},
                      ensure_ascii=False)


def checked(image):
    from io import BytesIO
    try:
        from PIL import Image
        with Image.open(BytesIO(image)) as art:
            if art.format not in ("PNG", "JPEG") or not (128 <= art.width <= 4096 and 80 <= art.height <= 4096):
                raise ValueError
            art.load()
    except ImportError:
        raise core.APIError(503, "art_decoder_missing") from None
    except (OSError, ValueError, Image.DecompressionBombError):
        raise core.APIError(502, "invalid_story_image") from None


def portrait(db, actor, identifier):
    row = db.execute("""SELECT * FROM family_portrait WHERE id=? AND member=? AND family=?
                        AND revoked IS NULL AND provider=?""",
                     (identifier, actor["member"], actor["family"],
                      os.getenv("LEVELTALES_STORY_PROVIDER", "fixture"))).fetchone()
    if not row:
        raise core.APIError(409, "portrait_unavailable")
    return row


def portraits(db, actor, method, body):
    import base64
    from io import BytesIO
    member, family = actor["member"], actor["family"]
    provider = os.getenv("LEVELTALES_STORY_PROVIDER", "fixture")
    if method == "POST":
        if body.get("revoke"):
            record = portrait(db, actor, core._string(body, "revoke", 36))
            db.execute("UPDATE family_portrait SET image=NULL,revoked=? WHERE id=?", (core.now(), record["id"]))
            for row in db.execute("SELECT id,brief FROM read_along_story WHERE member=? AND book IS NULL",
                                  (member,)).fetchall():
                if json.loads(row["brief"]).get("portraitID") == record["id"]:
                    db.execute("UPDATE read_along_story SET state='discarded',lease=NULL WHERE id=?", (row["id"],))
                    for table in ("read_along_art", "read_along_redraw"):
                        db.execute(f"DELETE FROM {table} WHERE story=?", (row["id"],))
            db.execute("DELETE FROM read_along_plan WHERE member=? AND story IS NULL AND instr(brief,?)>0",
                       (member, record["id"]))
        else:
            if body.get("guardianConsent") != "cartoon-v1" or body.get("provider") != provider:
                raise core.APIError(403, "portrait_consent_required")
            if db.execute("SELECT count(*) FROM family_portrait WHERE member=? AND revoked IS NULL",
                          (member,)).fetchone()[0] >= 3:
                raise core.APIError(409, "portrait_limit")
            try:
                image = base64.b64decode(core._string(body, "cartoon", 110000), validate=True)
            except ValueError:
                raise core.APIError(422, "invalid_story_image") from None
            checked(image)
            from PIL import Image
            with Image.open(BytesIO(image)) as art:
                output = BytesIO()
                art.thumbnail((384, 384))
                art.convert("RGB").save(output, "JPEG", quality=85)
            db.execute("INSERT INTO family_portrait VALUES (?,?,?,?,?,?,?,NULL)",
                       (core.new_id(), member, family, provider, "cartoon-v1", core.now(), output.getvalue()))
    elif method != "GET":
        raise core.APIError(404, "not_found")
    rows = db.execute("""SELECT * FROM family_portrait WHERE member=? AND family=? AND revoked IS NULL
                         AND provider=? ORDER BY rowid DESC""", (member, family, provider))
    return 200, {"provider": provider, "items": [{"id": r["id"], "image": base64.b64encode(r["image"]).decode()}
                                                for r in rows]}


def contact_sheet(images):
    from io import BytesIO
    from PIL import Image, ImageOps
    sheet = Image.new("RGB", (1280, 480), "#faf6e9")
    for i, data in enumerate(images):
        with Image.open(BytesIO(data)) as image:
            tile = ImageOps.contain(image.convert("RGB"), (316, 236))
            sheet.paste(tile, (i % 4 * 320, i // 4 * 240))
    result = BytesIO()
    sheet.save(result, "JPEG", quality=85)
    return result.getvalue()


def reserve_estimate(db, row, stage, page):
    """Conservative per-deployment cost estimates, independent of customer credits."""
    try:
        ceiling = int(os.getenv("LEVELTALES_BOOK_BUDGET_MICROS", "0"))
        amount = int(os.getenv("LEVELTALES_" + stage.upper() + "_MICROS", "0"))
    except ValueError:
        raise core.APIError(503, "budget_configuration_invalid") from None
    if min(amount, ceiling) < 0 or (ceiling and not amount) or max(amount, ceiling) > 10**12:
        raise core.APIError(503, "budget_configuration_invalid")
    if ceiling:
        spent = db.execute("SELECT COALESCE(SUM(estimate),0) FROM story_cost WHERE story=?",
                           (row["id"],)).fetchone()[0]
        if amount + spent > ceiling:
            raise core.APIError(429, "art_budget")
    db.execute("INSERT INTO story_cost VALUES (?,?,?,?,?,?)",
               (row["id"], row["provider"], stage, page, amount, core.now()))
