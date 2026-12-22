"""Reviewed templates and versioned references shared with the iOS bundle."""
import json
from functools import lru_cache
import os
from pathlib import Path
from . import core

ROOT = Path(__file__).resolve().parents[1] / "LevelTales/ReadAlongMedia/Family"
FIT = json.loads((ROOT.parent / "Cottage" / "fit4.json").read_text())
SCENES = {item["id"]: item for item in json.loads((ROOT / "stories.json").read_text())}
LOOKS = ("Yaya, chestnut waves, two-leaf sprout, sage overalls", "Taotao, twin flower buns, peach embroidered dress", "Yuebao, wavy brown hair, lavender moon pajamas")
SECOND_LOOKS = ("side-swept black hair, green sprout, jade jacket", "twin buns with flowers, red jacket", "black bob with hair clips, blue jacket")
LEGACY_LOOKS = ("short dark hair, orange shirt", "brown twin buns, teal shirt", "dark curls, purple shirt")
STYLE = ("Original warm matte 3D clay miniature picture book, soft tactile felt grain, rounded "
         "features, soft bounce lighting. Landscape composition, full bleed, no text, no collage. "
         "Keep identity, face, hair, skin tone and proportions of the reference child. "
         "Follow the scene, not the reference pose. Do not add absent characters.")


SLOTS = ("pajamas cape raincoat spacesuit", "bunny tiger pilot crown dino",
         "boots slippers shoes skates", "bunnyPal turtle bear bird")


GEAR = {
    "pajamas": "navy moon and star pajamas", "cape": "pink scalloped embroidered cape",
    "raincoat": "yellow raincoat with frog pockets", "spacesuit": "white and sky blue astronaut suit",
    "bunny": "pink floral rabbit ear hat", "tiger": "orange tiger hat with tassels",
    "pilot": "blue aviator hat with goggles", "crown": "gold crown with pink star",
    "dino": "green knitted dinosaur hat with orange spikes", "boots": "yellow cloud rain boots",
    "slippers": "pink bunny slippers", "shoes": "red gold star sneakers", "skates": "blue star skates",
    "bunnyPal": "white plush bunny holding a crescent", "turtle": "green plush turtle with flower shell",
    "bear": "tan teddy with red bow", "bird": "yellow plush chick with flower and bow",
}


# Array positions match the nine numbered outfits in Cottage/v5.
COLLECTION = (
    ("green acorn dungarees and cream jumper", "sprout newsboy cap", "brown lace up boots"),
    ("navy sailor shorts and striped shirt", "white sailor hat", "navy canvas shoes"),
    ("red tang jacket and teal pants", "red lion dance cap", "red cloud slippers"),
    ("strawberry apron dress", "strawberry beret", "red Mary Janes"),
    ("pink lotus skirt and celadon jacket", "paired pink lotus clips", "mint lotus shoes"),
    ("honey cardigan and brown skirt", "teddy ear headband", "caramel T strap boots"),
    ("blue knit and fluffy shorts", "ivory lamb hat", "shearling boots"),
    ("navy star cape and violet shorts", "navy star wizard hat", "gold buckle navy boots"),
    ("lilac striped pajamas", "lavender rabbit hat", "lavender bunny slippers"),
)
V5_SLOTS = tuple(tuple(prefix + str(i) for i in range(len(COLLECTION)))
                 for prefix in ("body", "hat", "feet")) + (tuple(SLOTS[3].split()),)
for column, keys in enumerate(V5_SLOTS[:3]):
    GEAR.update({key: COLLECTION[i][column] for i, key in enumerate(keys)})


def v5_sprites(child, layers):
    if type(child) is not int or child not in range(3) or len(layers) not in (3, 4) or any(
            key not in slot for key, slot in zip(layers, V5_SLOTS)):
        raise core.APIError(422, "invalid_outfit")
    body, hat, feet, *friend = layers
    return ["v5/" + body, "v5/" + feet, f"v5/head{child}-{hat[-1]}", *friend]


def appearance(brief):
    if brief.get("portraitID"):
        return {"identity": "custom portrait; preserve visible traits; do not substitute a doll"}
    result = {"identity": "same reference face, hair, age, proportions and embroidery"}
    slots = V5_SLOTS if brief.get("referenceVersion") == 5 else [slot.split() for slot in SLOTS]
    for name, slot in zip(("clothes", "hat", "shoes", "companion"), slots):
        result[name] = next((GEAR[k] for k in brief.get("layers", []) if k in slot),
                            "as pictured in reference; no additions")
    return result


def configure(options, body):
    key = body.get("template")
    if key is None and os.getenv("LEVELTALES_STORY_PROVIDER", "fixture") == "fixture":
        return options
    kid = body.get("portrait")
    if (not isinstance(key, str) or key not in SCENES or type(kid) != int
            or kid not in range(len(LOOKS)) or options["pageCount"] not in (8, 12, 16)):
        raise core.APIError(422, "invalid_family_template")
    interests = body.get("interests", [])
    if (not isinstance(interests, list) or len(interests) > 3 or
            any(tag not in ("恐龙", "太空", "火车", "动物", "海洋", "魔法", "森林", "彩虹") for tag in interests)):
        raise core.APIError(422, "invalid_interests")
    layers = body.get("layers", [])
    auto = body.get("autoDress", False)
    if type(auto) is not bool or not isinstance(layers, list) or len(layers) > 4:
        raise core.APIError(422, "invalid_outfit")
    if body.get("referenceVersion") == 5 and not body.get("portraitID"):
        v5_sprites(kid, layers)
        options.update(interests=interests, layers=list(layers), autoDress=auto, template=key,
                       portrait=kid, theme=SCENES[key]["title"], referenceVersion=5)
        return options
    ordered = [item for slot in SLOTS for item in slot.split() if item in layers]
    if len(ordered) != len(layers) or any(sum(it in ordered for it in s.split()) > 1 for s in SLOTS):
        raise core.APIError(422, "invalid_outfit")
    if body.get("portraitID"):
        ordered, auto = [], False
    elif auto:
        costume = "pajamas" if key in ("sleep", "trip") else "cape"
        ordered = [costume] + [it for it in ordered if it not in SLOTS[0].split()]
    options.update(interests=interests, layers=ordered, autoDress=auto)
    options.update(template=key, portrait=kid, theme=SCENES[key]["title"], referenceVersion=4)
    return options


def outline(brief):
    english = brief["language"] == "en"
    name = brief.get("character") or ("Sunny" if english else "小芽")
    lines = SCENES[brief["template"]]["english" if english else "chinese"]
    n = brief["pageCount"]
    motif = brief.get("motif", 0)
    pal = (["Bear", "Fox", "Bunny", "Otter", "Dino", "Panda"] if english else
           ["小熊", "小狐狸", "小兔子", "海獭", "小恐龙", "熊猫"])[motif % 6]
    bridges = SCENES[brief["template"]]["extraEnglish" if english else "extraChinese"]
    tags = brief.get("interests", [])
    topics = dict(zip(("恐龙", "太空", "火车", "动物", "海洋", "魔法", "森林", "彩虹"),
                      ("dinosaurs", "space", "trains", "animals", "the ocean", "magic", "the forest", "a rainbow")))
    pages = []
    for i, line in enumerate(lines):
        text = line.replace("@", name)
        if tags and i == 0:
            text += " A sticker showed " + topics[tags[0]] + "." if english else "衣角贴着一张" + tags[0] + "贴纸。"
        if motif and i == 0:
            text = (pal + " peeked from a picture book. " if english else pal + "从故事书里探出头。") + text
        if motif and i == 4:
            text += " " + pal + " was listening." if english else pal + "也竖起耳朵听。"
        if motif and i == 7:
            text += " " + pal + " slipped back into the book." if english else pal + "轻轻合上了书。"
        if i == 0 and brief.get("previousStory"):
            text = ("The next morning, a new adventure began. " if english else "第二天，又有了新故事。") + text
        pages.append(text)
        if n == 16 or (n == 12 and i % 2 == 0):
            pages.append(bridges[i])
    return pages


def sprites(child, layers):
    clothes, hat, shoes, friend = (next((key for key in layers if key in slot.split()), None)
                                    for slot in SLOTS)
    if not (clothes or hat or shoes):
        return [f"kid{child}"] + ([friend] if friend else [])
    body = ("short-" if shoes else "") + (clothes or f"stand{child}")
    return [key for key in (body, f"head{child}" if clothes else None, hat, shoes, friend) if key]


def reference(brief):
    return _render(brief["referenceVersion"], brief["portrait"], tuple(brief.get("layers", [])))


@lru_cache(maxsize=48)
def _render(version, child, layers):
    from io import BytesIO
    from PIL import Image
    if version == 5:
        keys = v5_sprites(child, layers)
    elif version not in (1, 2, 3, 4):
        raise core.APIError(409, "reference_version")
    elif type(child) != int or child not in range(3) or any(
            not any(key in slot.split() for slot in SLOTS) for key in layers):
        raise core.APIError(422, "invalid_outfit")
    if version == 1 and not layers:
        return (ROOT / f"kid{child}-0.jpg").read_bytes()
    folder = ROOT.parent / "Cottage"
    if version in (3, 4):
        keys = sprites(child, layers)
    elif version < 3:
        folder = folder / "v2"
        keys = [f"kid{child}", *layers]
    with Image.open(folder / (keys[0] + ".png")) as base:
        image = Image.new("RGBA", base.size)
    fit = FIT[str(child)] if version == 4 else {}
    for key in keys:
        with Image.open(folder / (key + ".png")) as layer:
            rgba = layer.convert("RGBA")
            width, height, x, y = fit.get(key, (*rgba.size, 0, 0))
            if (width, height) != rgba.size:
                rgba = rgba.resize((width, height), Image.Resampling.LANCZOS)
            image.alpha_composite(rgba, (x, y))
    background = Image.new("RGB", image.size, "white")
    background.paste(image, mask=image.getchannel("A"))
    data = BytesIO()
    background.save(data, "JPEG", quality=93)
    return data.getvalue()


def scene(brief, page, pages):
    rule = ""
    if brief["template"] == "trip" and page > len(pages) // 2:
        rule = "Father is away. Never show him in this room, even if mentioned."
    rule += " Lock the reference outfit on every page, even when changing pose or location."
    friend = next((it for it in brief.get("layers", []) if it in SLOTS[3].split()), None)
    companion = "none"
    if friend:
        companion = "required" if page in (1, len(pages)) or any(
            word in pages[page-1].lower() for word in ("伙伴", "玩偶", "玩具", "plush", "companion")
        ) else "optional"
        rule += " The selected plush is a prop, never replace it with a story animal."
    if brief.get("referenceVersion") in (3, 4, 5):
        rule += " Soft vinyl collectible doll with expressive amber eyes and plush embroidered fabrics."
    looks = {4: LOOKS, 3: LOOKS, 2: SECOND_LOOKS}.get(brief.get("referenceVersion"), LEGACY_LOOKS)
    return json.dumps({"lockedAppearance": appearance(brief), "plushPresence": companion, "look": "match reference" if brief.get("portraitID") or brief.get("layers") else looks[brief["portrait"]],
                       "wardrobeAndCompanion": brief.get("layers", []), "page": page, "requiredScene": pages[page-1],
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
    sheet = Image.new("RGB", (1280, ((len(images)+3)//4)*240), "#faf6e9")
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
