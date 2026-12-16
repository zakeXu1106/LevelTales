"""Versioned system cast. Family model IDs never enter this public asset registry."""
from pathlib import Path
import hashlib
import json
import os
import re

SYSTEM = ("bedtime", "story_day", "dad", "english_native")
SCENES = ("anytime", "bedtime", "daytime")
RECIPE = "whole-page-24k-v1"


def registry():
    path = Path(os.environ.get("LEVELTALES_VOICE_ROLES", Path(__file__).with_suffix(".json")))
    data = json.loads(path.read_text(encoding="utf-8"))
    if not re.fullmatch("[a-zA-Z0-9_-]{1,48}", data["version"]):
        raise ValueError("invalid voice registry version")
    for role in (*SYSTEM, "child_character"):
        entry = data["voice_roles"][role]
        for config in (entry, entry.get("gb")):
            if config is None:
                continue
            if (config["provider"] != "bailian" or config["model"] not in ("cosyvoice-v3-flash", "cosyvoice-v3-plus")
                    or not 0.5 <= config["rate"] <= 2 or not all(
                        re.fullmatch("[a-zA-Z][a-zA-Z0-9_-]{2,48}", config[field])
                        for field in ("voice_id", "fallback_voice_id"))):
                raise ValueError("invalid system voice")
    return data


def variant(config, key, language):
    role = key.removesuffix("-fallback")
    fallback = role != key
    if role in ("english_native-us", "english_native-gb") and language == "en":
        entry = config["voice_roles"]["english_native"]
        if role.endswith("-gb"):
            entry = entry.get("gb")
        role = "english_native"
    elif role in ("bedtime", "dad", "story_day"):
        entry = config["voice_roles"][role]
    else:
        raise ValueError("invalid book role")
    if not entry or (language == "zh_en_mixed" and entry.get("bilingual") != ("fallback" if fallback else "primary")):
        raise ValueError("unsupported voice language or accent")
    return {"provider": entry["provider"], "model": entry["model"], "voice_role": role,
            "voice_id": entry["fallback_voice_id" if fallback else "voice_id"], "rate": entry["rate"],
            "version": config["version"], "key": key}


def cache_key(book_id, segment_id, text, selection, emotion, locale):
    return hashlib.sha256(json.dumps([book_id, segment_id, text, selection, emotion, locale, RECIPE],
                                     sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def theme_metadata(theme):
    for pattern, scene, emotion in [
        ("睡前|晚安|安抚|bedtime|sleep", "bedtime", "soothing"),
        ("家人|亲子|family", "anytime", "family"),
        ("探索|科普|科学|science", "daytime", "knowledge"),
        ("冒险|勇气|adventure", "daytime", "adventure"),
        ("搞笑|funny", "daytime", "funny"),
        ("动物|节日|animal", "daytime", "lively"),
    ]:
        if re.search(pattern, theme, re.I):
            return scene, emotion
    return "anytime", "habit"


def metadata(book):
    catalog = Path(__file__).resolve().parents[1] / "LevelTales/ReadAlongMedia/voice-scenes.json"
    info = json.loads(catalog.read_text()).get(book["versionID"], {})
    segments = []
    for p, page in enumerate(book["pages"], 1):
        for n, text in enumerate(page["sentences"], 1):
            key = f"p{p}_s{n}"
            kind = info.get("segments", {}).get(key, "narration")
            segments.append({"segment_id": key, "type": kind, "text": text})
    low, high = (36, 72) if book["ageBand"] == "3–6" else (0, 36)
    return {"book_id": book["id"], "language": {"en-US": "en", "zh-CN": "zh"}.get(book["language"], "zh_en_mixed"),
            "age_min_months": low, "age_max_months": high, "scene": info.get("scene", "anytime"),
            "emotion": info.get("emotion", "habit"), "tags": info.get("tags", []), "segments": segments,
            "has_dialogue_segments": any(s["type"] != "narration" for s in segments)}
