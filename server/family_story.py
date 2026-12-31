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
        "traitZh": "温柔细心、爱轻声安慰人，但一害羞两只长耳朵就会偷偷打结",
        "traitEn": "gentle and soothing, yet shyly knots its two long ears when flustered",
        "quirkZh": "害羞或突然被夸时，两只长耳朵会悄悄打个蝴蝶结，要深吸一口气才解开",
        "quirkEn": "ties its two long ears into a tiny knot whenever shy, untying them after a deep breath",
        "catchphraseZh": "耳朵打结啦，呼——慢一点就好。",
        "catchphraseEn": "Ears in a knot—breathe slow, we got this.",
        "appearance": "white plush bunny holding a crescent moon",
        "keywords": ("月光兔", "小兔", "兔子", "moonlight bunny", "bunny"),
        "openZh": "月光兔害羞得耳朵打结，轻声说：“慢一点就好。”",
        "openEn": "Moonlight Bunny knotted its ears shyly.",
        "midZh": "月光兔深吸一口气解开耳朵结，轻轻贴过来打气。",
        "midEn": "Moonlight Bunny untied its ears to cheer.",
        "endZh": "月光兔笑着晃晃长耳朵：“慢一点，真的行！”",
        "endEn": "Moonlight Bunny wiggled its ears with joy.",
    },
    "turtle": {
        "id": "turtle",
        "zh": "小乌龟",
        "en": "Little Turtle",
        "traitZh": "沉稳耐心、爱当节奏小队长，出发前总要扶正花朵壳数三下",
        "traitEn": "calm and patient, always straightening its flower shell and counting to three before moving",
        "quirkZh": "每次出发前都要认真扶正花朵壳，笃定地数“一、二、三，稳稳走”",
        "quirkEn": "straightens its flower shell and counts one-two-three before every big step",
        "catchphraseZh": "扶正壳，一、二、三，稳稳走！",
        "catchphraseEn": "Shell straight—one, two, three, steady!",
        "appearance": "green plush turtle with flower shell",
        "keywords": ("小乌龟", "乌龟", "little turtle", "turtle"),
        "openZh": "小乌龟扶正花朵壳，认真数：“一、二、三，稳稳走！”",
        "openEn": "Little Turtle fixed its shell. One, two, go!",
        "midZh": "小乌龟拍拍花朵壳，一二三稳稳带路。",
        "midEn": "Little Turtle counted to three, steady.",
        "endZh": "小乌龟得意地扶正壳：“一二三，我们做到啦！”",
        "endEn": "Little Turtle tapped its shell with pride.",
    },
    "bear": {
        "id": "bear",
        "zh": "勇气小熊",
        "en": "Brave Bear",
        "traitZh": "爱当大英雄、其实最怕挠痒痒，一紧张就忍不住扶红领结",
        "traitEn": "acts like a big hero yet is super ticklish and straightens its red bow whenever nervous",
        "quirkZh": "嘴上说着我最勇敢，其实最怕挠痒痒，一紧张就会偷偷扶正胸口的红领结",
        "quirkEn": "claims to be fearless yet is super ticklish and fiddles with its red bow when nervous",
        "catchphraseZh": "扶好红领结，呼——勇敢开工！",
        "catchphraseEn": "Red bow straight—brave mode on!",
        "appearance": "tan plush teddy bear with red bow",
        "keywords": ("勇气小熊", "小熊", "brave bear", "bear", "teddy"),
        "openZh": "勇气小熊扶了扶红领结：“别挠痒痒，我最勇敢！”",
        "openEn": "Brave Bear fixed its red bow. No tickles!",
        "midZh": "勇气小熊捂着怕痒的肚子，扶正领结打气。",
        "midEn": "Brave Bear held its bow and cheered loudly.",
        "endZh": "勇气小熊挺起红领结：“呼——今天也超勇敢！”",
        "endEn": "Brave Bear beamed and gave a brave hug.",
    },
    "bird": {
        "id": "bird",
        "zh": "小黄鸟",
        "en": "Little Yellow Bird",
        "traitZh": "活泼好奇、爱抢拍报数，偏偏每次数数都老跳过“3”",
        "traitEn": "bouncy and curious, loves jumping the beat and always skips the number three when counting",
        "quirkZh": "一兴奋就抢拍啾啾报数，每次数“一、二、四！”老把“三”漏掉，还要孩子帮忙补上",
        "quirkEn": "gets excited and counts one-two-four, always skipping three for the child to fix",
        "catchphraseZh": "一、二、四！哎呀，三去哪儿啦？",
        "catchphraseEn": "One, two, four! Oops, where is three?",
        "appearance": "yellow plush chick with flower and bow",
        "keywords": ("小黄鸟", "小鸟", "小黄鸡", "little yellow bird", "yellow bird", "bird", "chick"),
        "openZh": "小黄鸟抢拍喊：“一、二、四！哎呀，漏了三！”",
        "openEn": "Little Yellow Bird sang: one, two, four!",
        "midZh": "小黄鸟歪头数一二四，等你帮忙补上三。",
        "midEn": "Little Yellow Bird skipped three again!",
        "endZh": "小黄鸟扑棱翅膀：“一、二、三！这次数对啦！”",
        "endEn": "Little Yellow Bird chirped: one, two, three!",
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
    "恐龙": ("小恐龙举起小红旗喊：“出发当小队长！”", "A tiny dinosaur waved a flag: lead the way!"),
    "太空": ("太空小飞船滴滴响，邀你一起去探险。", "A little space rocket beeped: ready to zoom?"),
    "火车": ("彩色小火车鸣笛呜呜：“请小司机上车！”", "A colorful train tooted: all aboard, driver!"),
    "动物": ("木头小动物排成一队，探头想跟着凑热闹。", "Wooden animals lined up to join the fun."),
    "海洋": ("海洋贝壳瓶里咕噜响，像在悄悄传暗号。", "An ocean shell jar hummed a secret signal."),
    "魔法": ("发光魔法棒咻地闪一下，等你说出咒语。", "A glowing magic wand zapped: say the spell!"),
    "森林": ("森林树叶沙沙挥手，邀你去找小秘密。", "Forest leaves rustled for a tiny quest."),
    "彩虹": ("彩虹光斑跳到墙上，眨着眼带头往前跑。", "A rainbow beam hopped across the wall ahead."),
}

INTEREST_CALLBACKS = {
    "恐龙": (
        ("小恐龙摇摇尾巴，帮忙探路又报站。", "The little dinosaur scouted ahead for us."),
        ("小恐龙敲敲小旗子，为今天的冒险喝彩。", "The little dinosaur waved its flag in cheer."),
    ),
    "太空": (
        ("太空小雷达转呀转，指出了闪亮的新方向。", "The space radar spun and showed the way."),
        ("太空小飞船闪起星星灯，宣布任务成功。", "The space rocket lit up tiny stars of joy."),
    ),
    "火车": (
        ("小火车咔嚓咔嚓转个弯，稳稳拉着往前。", "The toy train chugged round the bend."),
        ("小火车叮的一声进站，车厢装满开心。", "The toy train dinged into the happy station."),
    ),
    "动物": (
        ("小动物们嘀嘀咕咕出主意，陪着试了一回。", "The little animals whispered a clever plan."),
        ("小动物们排排坐好，一起鼓起小掌声。", "The wooden animals clapped in a cozy row."),
    ),
    "海洋": (
        ("海浪贝壳闪了闪微光，提醒大家深呼吸。", "The ocean shell glowed to say breathe slow."),
        ("海洋贝壳哼起轻快浪花歌，庆祝过关啦。", "The ocean shell hummed a cheerful wave song."),
    ),
    "魔法": (
        ("魔法棒轻轻一点，变出一串金色小星光。", "The magic wand tapped and sparked gold dust."),
        ("魔法棒转了个圆圈，把好运留在身边。", "The magic wand twirled a bright happy ring."),
    ),
    "森林": (
        ("森林里飘来一片小绿叶，帮忙指了指前头。", "A green forest leaf drifted to point ahead."),
        ("森林树叶哗啦啦鼓掌，风里满是清香。", "Forest leaves clapped in the gentle breeze."),
    ),
    "彩虹": (
        ("彩虹光斑晃出七种颜色，照亮了新办法。", "The rainbow glow lit up a brand-new idea."),
        ("彩虹光斑搭起一座小桥，暖暖落在手心里。", "The rainbow beam arched softly into a smile."),
    ),
}

SCENE_HOOKS = {
    "school": {
        "parentHookZh": "用“往口袋吹抱抱”把分离焦虑变成小秘密游戏，最甜的互动是和孩子一起往兜里吹一口气。",
        "parentHookEn": "Turns preschool drop-off jitters into a secret pocket-hug game; kids love blowing an invisible hug into their pocket with you.",
        "refrainZh": "按按口袋——噗！抱抱还在里面呢！",
        "refrainEn": "Pat the pocket—poof! A hug is still inside!",
    },
    "brush": {
        "parentHookZh": "把不肯张嘴变成“泡泡小火车开隧道”，让孩子自己点名从哪边出发，轻松化解刷牙拉锯。",
        "parentHookEn": "Turns tight-lipped brushing battles into a playful bubble-train ride; kids love picking which side the train visits first.",
        "refrainZh": "呜呜刷呀刷，白山转个圈——下一站！",
        "refrainEn": "Choo-choo, brush and spin—next tooth station!",
    },
    "sleep": {
        "parentHookZh": "把怕黑听响声变成“给墙上小星星打招呼”，陪孩子挥手找星星，安心迎接独自入睡。",
        "parentHookEn": "Turns bedtime curtain-rustle fears into waving at a bedside star; kids love listening for the cozy cup clink.",
        "refrainZh": "小星星眨眨眼，叮——我在这里守着你。",
        "refrainEn": "Twinkle, little star, ding—I'm glowing right here.",
    },
    "shot": {
        "parentHookZh": "不催孩子“别哭”，改让小熊先说害怕，一起吹走墙上胖云朵，用慢呼气陪孩子撑过那一秒。",
        "parentHookEn": "Skips 'don't cry' lectures by letting Bear feel scared first; kids love blowing away the wall cloud with slow breaths.",
        "refrainZh": "害怕也没关系，呼——一起把云吹远吧！",
        "refrainEn": "Scared is okay—whoosh, blow the cloud away!",
    },
    "trip": {
        "parentHookZh": "从“藏拖鞋留爸爸”的真实小反抗开场，用月亮悄悄话接住想念，孩子最爱捂耳朵听暗号。",
        "parentHookEn": "Opens with hiding Dad's slipper to stop him leaving, then turns longing into a moon-whisper game kids love cupping ears for.",
        "refrainZh": "捂住小耳朵——月亮把晚安传过来啦！",
        "refrainEn": "Cup a little ear—the moon whispers good night!",
    },
    "share": {
        "parentHookZh": "不硬劝“快分享”，改用画小车票定规则，孩子既能开完这一站，又最爱喊“叮——换司机”。",
        "parentHookEn": "Replaces forced sharing with a handmade train-ticket rule; kids feel respected and love calling 'Ding, next driver!' at the station.",
        "refrainZh": "小火车进站，叮——轮到拿票的小司机！",
        "refrainEn": "Into the station, ding—ticket holder drives next!",
    },
    "pacifier": {
        "parentHookZh": "给奶嘴搭一张有星星的迷你小床，用抱抱和短歌接住空落落的小手，温柔告别不硬抢。",
        "parentHookEn": "Tucks the pacifier into a starry mini-bed instead of taking it away; kids love tapping along to one cozy cuddle song.",
        "refrainZh": "嘘——奶嘴盖好被，今晚换我抱抱你。",
        "refrainEn": "Shh—Binky's tucked in bed, tonight it's cuddle time.",
    },
    "baby": {
        "parentHookZh": "直面二胎家庭老大被冷落的委屈，约定“只属于我们的十分钟”，孩子最爱抢着当小鲸鱼讲师。",
        "parentHookEn": "Honors an older sibling's wish for Mom's attention with ten protected minutes; kids love leading the blue-whale dive together.",
        "refrainZh": "噗！十分钟潜进大海，只听你讲故事！",
        "refrainEn": "Splash! Ten minutes under the sea—just you and me!",
    },
}


class OutlinePages(list):
    """List of outline pages carrying optional parentHook/refrain metadata while staying list-compatible."""

    def __init__(self, pages, *, title="", parent_hook="", refrain=""):
        super().__init__(pages)
        self.title = title or ""
        self.parent_hook = parent_hook or ""
        self.refrain = refrain or ""

    def to_dict(self):
        pages = list(self)
        data = {"title": self.title, "beats": pages, "pages": pages}
        if self.parent_hook:
            data["parentHook"] = self.parent_hook
        if self.refrain:
            data["refrain"] = self.refrain
        return data


def outline_meta(brief):
    template = brief.get("template") if isinstance(brief, dict) else None
    hooks = SCENE_HOOKS.get(template)
    if not hooks:
        return {}
    english = brief.get("language") == "en"
    return {
        "parentHook": hooks["parentHookEn" if english else "parentHookZh"],
        "refrain": hooks["refrainEn" if english else "refrainZh"],
    }


def outline_bundle(brief):
    result = outline(brief)
    return result.to_dict() if isinstance(result, OutlinePages) else {
        "title": selected_idea(brief)["en" if brief["language"] == "en" else "zh"],
        "beats": list(result),
        "pages": list(result),
        **outline_meta(brief),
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
        "quirk": item["quirkEn"] if english else item["quirkZh"],
        "catchphrase": item["catchphraseEn"] if english else item["catchphraseZh"],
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
            or kid not in range(len(LOOKS)) or options["pageCount"] not in (6, 8, 10, 12, 16)):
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
    sep = " " if english else ""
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

    def decorate(text, i):
        if tags:
            if i == 0:
                prop_zh, prop_en = INTEREST_PROPS[tags[0]]
                text += (" " + prop_en) if english else prop_zh
            elif i == 3:
                mid_tag = tags[1] if len(tags) > 1 else tags[0]
                cb_zh, cb_en = INTEREST_CALLBACKS[mid_tag][0]
                text += (" " + cb_en) if english else cb_zh
            elif i == 6:
                cb_zh, cb_en = INTEREST_CALLBACKS[tags[0]][1]
                text += (" " + cb_en) if english else cb_zh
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
        return text

    pages = []
    if n == 6:
        for group in ((0,), (1, 2), (3,), (4,), (5, 6), (7,)):
            parts = []
            for idx in group:
                part = lines[idx].replace("@", name)
                if brief.get("idea") and len(group) == 1:
                    part += sep + bridges[idx].replace("@", name)
                parts.append(part)
            text = sep.join(parts)
            for idx in group:
                text = decorate(text, idx)
            pages.append(text)
    else:
        for i, line in enumerate(lines):
            text = line.replace("@", name)
            separate = n == 16 or (n == 12 and i % 2 == 0) or (n == 10 and i in (0, 6))
            detail = bridges[i].replace("@", name)
            if brief.get("idea") and not separate:
                text += sep + detail
            text = decorate(text, i)
            pages.append(text)
            if separate:
                pages.append(detail)
    meta = outline_meta(brief)
    return OutlinePages(
        pages,
        title=selected_idea(brief)["en" if english else "zh"],
        parent_hook=meta.get("parentHook", ""),
        refrain=meta.get("refrain", ""),
    )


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
    # Only these pronouns refer to the child. Page 8 refers to Dad alone.
    for page in (5, 9):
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


def _page_text(item):
    if isinstance(item, dict):
        return str(item.get("text") or "")
    return str(item or "")


def _page_visual_action(brief, page, item, explicit=None):
    if isinstance(explicit, str) and explicit.strip():
        return explicit.strip()
    if isinstance(item, dict):
        action = item.get("visualAction") or item.get("visual_action")
        if isinstance(action, str) and action.strip():
            return action.strip()
    actions = brief.get("visualActions") if isinstance(brief, dict) else None
    if isinstance(actions, list) and 1 <= page <= len(actions):
        candidate = actions[page - 1]
        if isinstance(candidate, str) and candidate.strip():
            return candidate.strip()
    return None


def scene(brief, page, pages, visual_action=None):
    current_item = pages[page - 1]
    current_text = _page_text(current_item)
    previous_text = _page_text(pages[page - 2]) if page > 1 else ""
    resolved_action = _page_visual_action(brief, page, current_item, visual_action)
    rule = ""
    if brief["template"] == "trip" and page > len(pages) // 2:
        rule = "Father is away. Never show him in this room, even if mentioned."
    rule += (" Keep the reference child's identity consistent across pages. "
             "Dress the child naturally for the story scene (no costume hats or rain boots in bed).")
    friend = selected_companion(brief)
    companion = "none"
    if friend:
        comp = COMPANIONS[friend]
        combined_lower = (current_text + " " + (resolved_action or "")).lower()
        mention_words = ("伙伴", "玩偶", "玩具", "plush", "companion") + comp["keywords"]
        companion = "required" if page in (1, len(pages)) or any(
            word in combined_lower for word in mention_words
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
        "requiredScene": resolved_action or current_text,
        "rule": rule.strip(),
        "previousContextOnly": previous_text,
    }
    if resolved_action:
        payload["storyText"] = current_text
    if brief.get("moonEdition"):
        board = MOON_BOARD[page - 1]
        payload.update(board)
        payload["rule"] = ("Only draw the listed cast. Recalled voices are invisible. Follow the shot and avoid list. "
                           "Same father throughout: short black hair, tan cardigan. Mother: long dark braid, sage blouse. "
                           "Home: oak window frame, amber lamp, navy curtains. Keep clothing identical to reference. "
                           "Page 8 shows ONLY father away, no child or companion. Page 10 is the reunion.")
        payload["plushPresence"] = ("required" if friend and page in (1, 3, 5, 7, 10) else "none")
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
