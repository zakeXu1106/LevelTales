"""Reviewed templates and versioned references shared with the iOS bundle."""
import json
from functools import lru_cache
import os
from pathlib import Path
from . import core

ROOT = Path(__file__).resolve().parents[1] / "LevelTales/ReadAlongMedia/Family"
FIT = json.loads((ROOT.parent / "Cottage" / "fit4.json").read_text())
SCENES = {item["id"]: item for item in json.loads((ROOT / "stories.json").read_text())}
IDEAS = {key: [item] for key, item in SCENES.items()}
for item in json.loads((ROOT / "ideas.json").read_text()):
    IDEAS[item["id"]].append(item)


def selected_idea(brief):
    return IDEAS[brief["template"]][brief.get("idea", 0)]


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


COMPANIONS = {
    "bunnyPal": {
        "id": "bunnyPal",
        "zh": "月光兔",
        "en": "Moonlight Bunny",
        "traitZh": "温柔细心、喜欢轻声安慰人",
        "traitEn": "gentle, attentive, and soothing with soft words",
        "appearance": "white plush bunny holding a crescent moon",
        "keywords": ("月光兔", "小兔", "兔子", "moonlight bunny", "bunny"),
        "openZh": "月光兔轻轻靠过来，温柔地陪着。",
        "openEn": "Moonlight Bunny stayed softly close.",
        "midZh": "月光兔贴贴耳朵，轻声安抚着。",
        "midEn": "Moonlight Bunny gave a soft nudge.",
        "endZh": "月光兔笑着点点头，一起分享温暖。",
        "endEn": "Moonlight Bunny smiled warmly too.",
    },
    "turtle": {
        "id": "turtle",
        "zh": "小乌龟",
        "en": "Little Turtle",
        "traitZh": "沉稳耐心、一步一步不着急",
        "traitEn": "calm, patient, and steady one step at a time",
        "appearance": "green plush turtle with flower shell",
        "keywords": ("小乌龟", "乌龟", "little turtle", "turtle"),
        "openZh": "小乌龟不慌不忙地跟在身旁。",
        "openEn": "Little Turtle walked calmly beside.",
        "midZh": "小乌龟点点头，一步一步慢慢来。",
        "midEn": "Little Turtle nodded, slow and steady.",
        "endZh": "小乌龟稳稳地拍拍壳，替大家高兴。",
        "endEn": "Little Turtle beamed with quiet pride.",
    },
    "bear": {
        "id": "bear",
        "zh": "勇气小熊",
        "en": "Brave Bear",
        "traitZh": "温暖勇敢、总在需要时给人打气",
        "traitEn": "warm, brave, and encouraging whenever things feel scary",
        "appearance": "tan plush teddy bear with red bow",
        "keywords": ("勇气小熊", "小熊", "brave bear", "bear", "teddy"),
        "openZh": "勇气小熊挺起胸膛，稳稳陪在身边。",
        "openEn": "Brave Bear stood ready right beside.",
        "midZh": "勇气小熊挥挥爪子，暖暖地打气。",
        "midEn": "Brave Bear waved a paw to cheer.",
        "endZh": "勇气小熊张开双臂，送上一个大抱抱。",
        "endEn": "Brave Bear shared a big brave hug.",
    },
    "bird": {
        "id": "bird",
        "zh": "小黄鸟",
        "en": "Little Yellow Bird",
        "traitZh": "活泼好奇、爱唱歌逗人开心",
        "traitEn": "cheerful, curious, and playful with little songs",
        "appearance": "yellow plush chick with flower and bow",
        "keywords": ("小黄鸟", "小鸟", "小黄鸡", "little yellow bird", "yellow bird", "bird", "chick"),
        "openZh": "小黄鸟拍拍翅膀，好奇地跟着出发。",
        "openEn": "Little Yellow Bird hopped along.",
        "midZh": "小黄鸟啾啾唱起轻快的歌，逗人开心。",
        "midEn": "Little Yellow Bird sang a happy note.",
        "endZh": "小黄鸟绕着飞了一圈，欢快地鼓掌。",
        "endEn": "Little Yellow Bird chirped with joy.",
    },
}

COMPANION_MOTIFS = (
    ("", ""),
    ("轻轻挥了挥手。", "waved a tiny hello."),
    ("眨了眨亮晶晶的眼睛。", "blinked bright eyes."),
    ("探出小脑袋看了看。", "peeked ahead curiously."),
    ("轻轻靠在肩头。", "leaned in gently."),
    ("开心地转了个小圈。", "did a happy little spin."),
)

SCENE_ATTIRE = {
    "school": "comfortable everyday preschool clothes with a small front pocket and soft shoes",
    "brush": "cozy home clothes or soft pajamas suitable for brushing teeth",
    "sleep": "soft, cozy bedtime pajamas suitable for sleeping (barefoot or soft socks, no outdoor hats or boots)",
    "shot": "comfortable everyday casual clothes with soft sleeves suitable for a clinic visit",
    "trip": "cozy home clothes and soft slippers, shifting to bedtime pajamas at night",
    "share": "comfortable everyday play clothes suitable for playing indoors",
    "pacifier": "soft, cozy bedtime pajamas suitable for winding down to sleep",
    "baby": "comfortable everyday home clothes suitable for reading together on the sofa",
}
DEFAULT_ATTIRE = "comfortable, scene-appropriate everyday children's clothes"

INTEREST_PROPS = {
    "恐龙": ("桌上摆着一只绿色小恐龙玩具。", "A little toy dinosaur waited nearby."),
    "太空": ("手边放着一本画满太空星球的绘本。", "A space planet book lay nearby."),
    "火车": ("地板上停着一列彩色小火车。", "A colorful toy train waited nearby."),
    "动物": ("桌角摆着几个木头小动物积木。", "Wooden animal blocks sat nearby."),
    "海洋": ("窗边放着一只装满海洋贝壳的小瓶子。", "A jar of ocean shells sat nearby."),
    "魔法": ("小手正拿着一根会发光的魔法棒。", "A little magic wand glowed nearby."),
    "森林": ("墙上挂着一幅绿油油的森林小画。", "A small forest picture hung nearby."),
    "彩虹": ("窗台折出一道小小的彩虹光斑。", "A tiny rainbow shone on the wall."),
}


def selected_companion(brief):
    explicit = brief.get("companion")
    if explicit in COMPANIONS:
        return explicit
    return next((it for it in brief.get("layers", []) if it in COMPANIONS), None)


def companion_profile(brief):
    key = selected_companion(brief)
    if not key:
        return None
    item = COMPANIONS[key]
    english = brief.get("language") == "en"
    return {
        "id": key,
        "name": item["en"] if english else item["zh"],
        "nameZh": item["zh"],
        "nameEn": item["en"],
        "personality": item["traitEn"] if english else item["traitZh"],
        "appearance": item["appearance"],
    }


def v5_sprites(child, layers):
    if type(child) is not int or child not in range(3) or len(layers) not in (3, 4) or any(
            key not in slot for key, slot in zip(layers, V5_SLOTS)):
        raise core.APIError(422, "invalid_outfit")
    body, hat, feet, *friend = layers
    return ["v5/" + body, "v5/" + feet, f"v5/head{child}-{hat[-1]}", *friend]


def appearance(brief):
    friend = selected_companion(brief)
    companion_desc = COMPANIONS[friend]["appearance"] if friend else "none; do not add a companion plush"
    attire = ("Exact reference outfit, hat, shoes and accessories whenever visible."
              if brief.get("moonEdition") else SCENE_ATTIRE.get(brief.get("template"), DEFAULT_ATTIRE))
    if brief.get("portraitID"):
        return {
            "identity": "custom portrait; preserve visible facial traits, hair, age and proportions; do not substitute a doll",
            "companion": companion_desc,
            "attire": attire,
        }
    return {
        "identity": "same reference face, hair, skin tone, age and proportions",
        "companion": companion_desc,
        "attire": attire,
    }


def configure(options, body):
    key = body.get("template")
    if key is None and os.getenv("LEVELTALES_STORY_PROVIDER", "fixture") == "fixture":
        return options
    kid = body.get("portrait")
    if (not isinstance(key, str) or key not in SCENES or type(kid) != int
            or kid not in range(len(LOOKS)) or options["pageCount"] not in (8, 12, 16)):
        raise core.APIError(422, "invalid_family_template")
    if "idea" in body:
        idea = body["idea"]
        if type(idea) is not int or idea not in range(len(IDEAS[key])):
            raise core.APIError(422, "invalid_family_template")
        options["idea"] = idea
    interests = body.get("interests", [])
    if (not isinstance(interests, list) or len(interests) > 3 or
            any(tag not in INTEREST_PROPS for tag in interests)):
        raise core.APIError(422, "invalid_interests")
    layers = body.get("layers", [])
    auto = body.get("autoDress", False)
    if type(auto) is not bool or not isinstance(layers, list) or len(layers) > 4:
        raise core.APIError(422, "invalid_outfit")
    explicit_companion = body.get("companion")
    if explicit_companion is not None and explicit_companion != "" and (
            not isinstance(explicit_companion, str) or explicit_companion not in COMPANIONS):
        raise core.APIError(422, "invalid_outfit")
    if body.get("referenceVersion") == 5 and not body.get("portraitID"):
        if not (len(layers) == 0 or (len(layers) == 1 and layers[0] in COMPANIONS)):
            v5_sprites(kid, layers)
        options.update(interests=interests, layers=list(layers), autoDress=auto, template=key,
                       portrait=kid, theme=SCENES[key]["title"], referenceVersion=5)
        if explicit_companion:
            options["companion"] = explicit_companion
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
    if explicit_companion:
        options["companion"] = explicit_companion
    options.update(template=key, portrait=kid, theme=SCENES[key]["title"], referenceVersion=4)
    return options


def outline(brief):
    english = brief["language"] == "en"
    name = brief.get("character") or ("Sunny" if english else "小芽")
    lines = selected_idea(brief)["english" if english else "chinese"]
    n = brief["pageCount"]
    motif = brief.get("motif", 0)
    friend_id = selected_companion(brief)
    comp = COMPANIONS.get(friend_id) if friend_id else None
    pal = (["Bear", "Fox", "Bunny", "Otter", "Dino", "Panda"] if english else
           ["小熊", "小狐狸", "小兔子", "海獭", "小恐龙", "熊猫"])[motif % 6]
    bridges = selected_idea(brief)["extraEnglish" if english else "extraChinese"]
    tags = brief.get("interests", [])
    pages = []
    for i, line in enumerate(lines):
        text = line.replace("@", name)
        separate = n == 16 or (n == 12 and i % 2 == 0)
        detail = bridges[i].replace("@", name)
        if brief.get("idea") and not separate:
            text += (" " if english else "") + detail
        if tags and i == 0:
            prop_zh, prop_en = INTEREST_PROPS[tags[0]]
            text += (" " + prop_en) if english else prop_zh
        if comp:
            if i == 0:
                if motif % 6:
                    m_zh, m_en = COMPANION_MOTIFS[motif % 6]
                    beat = f"{comp['en']} {m_en}" if english else f"{comp['zh']}{m_zh}"
                else:
                    beat = comp["openEn"] if english else comp["openZh"]
                text += (" " + beat) if english else beat
            elif i == 4:
                beat = comp["midEn"] if english else comp["midZh"]
                text += (" " + beat) if english else beat
            elif i == 7:
                beat = comp["endEn"] if english else comp["endZh"]
                text += (" " + beat) if english else beat
        else:
            if motif and i == 0:
                text = (pal + " peeked from a picture book. " if english else pal + "从故事书里探出头。") + text
            if motif and i == 4:
                text += " " + pal + " was listening." if english else pal + "也竖起耳朵听。"
            if motif and i == 7:
                text += " " + pal + " slipped back into the book." if english else pal + "轻轻合上了书。"
        if i == 0 and brief.get("previousStory"):
            text = ("The next morning, a new adventure began. " if english else "第二天，又有了新故事。") + text
        pages.append(text)
        if separate:
            pages.append(detail)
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


MOON_BOARD = json.loads(Path(__file__).with_name("moon_board.json").read_text())
MOON_TITLE = "爸爸把晚安藏在月亮里"


def moon_pages(brief):
    name = brief.get("character") or ("芽芽", "桃桃", "月宝")[brief["portrait"]]
    pages = json.loads((ROOT / "Trip/pages.json").read_text())
    # Only these pronouns refer to the child. Pages 5 and 14 refer to Dad.
    for page in (8, 10, 11, 15):
        if brief["portrait"] == 1:
            pages[page - 1] = pages[page - 1].replace("他", "她")
    if name != "芽芽":
        pages = [text.replace("小嫩芽", "小宝贝").replace("芽芽", name) for text in pages]
    return pages


def story_reference(brief):
    """Reference image for AI storybook generation: protagonist identity + optional companion only."""
    if brief.get("moonEdition"):
        return reference(brief)
    friend = selected_companion(brief)
    return _render(4, brief["portrait"], (friend,) if friend else ())


@lru_cache(maxsize=48)
def _render(version, child, layers):
    from io import BytesIO
    from PIL import Image
    if version == 5 and (not layers or (len(layers) == 1 and layers[0] in COMPANIONS)):
        version = 4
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
        folder = Path(__file__).resolve().parent / "assets/cottage-v2"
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
    rule += (" Keep the reference child's identity consistent across pages. "
             "Dress the child naturally for the story scene (no costume hats or rain boots in bed).")
    friend = selected_companion(brief)
    companion = "none"
    if friend:
        comp = COMPANIONS[friend]
        page_lower = pages[page - 1].lower()
        mention_words = ("伙伴", "玩偶", "玩具", "plush", "companion") + comp["keywords"]
        companion = "required" if page in (1, len(pages)) or any(
            word in page_lower for word in mention_words
        ) else "optional"
        rule += (f" Keep the selected companion ({comp['en']}: {comp['appearance']}) "
                 "consistent with the reference image whenever it appears in the scene.")
    if brief.get("referenceVersion") in (3, 4, 5):
        rule += " Soft vinyl collectible doll with expressive amber eyes and warm picture book textures."
    looks = {4: LOOKS, 3: LOOKS, 2: SECOND_LOOKS}.get(brief.get("referenceVersion"), LEGACY_LOOKS)
    payload = {
        "lockedAppearance": appearance(brief),
        "plushPresence": companion,
        "look": "match reference" if brief.get("portraitID") or friend else looks[brief["portrait"]],
        "companion": companion_profile(brief),
        "page": page,
        "requiredScene": pages[page - 1],
        "rule": rule.strip(),
        "previousContextOnly": pages[page - 2] if page > 1 else "",
    }
    if brief.get("moonEdition"):
        board = MOON_BOARD[page - 1]
        payload.update(board)
        payload["rule"] = ("Only draw the listed cast. Recalled voices are invisible. Follow the shot and avoid list. "
                           "Same father throughout: short black hair, tan cardigan. Mother: long dark braid, sage blouse. "
                           "Home: oak window frame, amber lamp, navy curtains. Keep clothing identical to reference. "
                           "Page 14 shows ONLY father away, no child or companion. Page 16 is the reunion.")
        payload["plushPresence"] = ("required" if friend and page in (1, 4, 8, 12, 16) else "none")
        payload["rule"] += (" Include the selected plush beside the child." if payload["plushPresence"] == "required"
                            else " Do not draw any plush companion.")
    return json.dumps(payload, ensure_ascii=False)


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
