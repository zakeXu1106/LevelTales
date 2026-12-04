"""Editorial settings shared by families. No child profile or playback request data."""
import json
import os
from datetime import date
from pathlib import Path
from uuid import UUID


def _rows(values):
    if not isinstance(values, list):
        return []
    result = {}
    for item in values[:366 * 2]:
        if not isinstance(item, dict):
            continue
        try:
            day = date.fromisoformat(item["day"]).isoformat()
            version = str(UUID(item["versionId"]))
        except (ValueError, KeyError, TypeError, AttributeError):
            continue
        if item.get("age") not in ("younger", "older", "all") or item.get("language") not in ("zh-CN", "en-US"):
            continue
        age, language = item["age"], item["language"]
        result[day, age, language] = {"day": day, "age": age, "language": language, "versionId": version}
    return list(result.values())


def editorial_configuration():
    filename = os.environ.get("LEVELTALES_READ_ALONG_DISCOVERY")
    payload = {}
    if filename:
        try:
            with Path(filename).open("rb") as source:
                raw = source.read(128_001)
            candidate = json.loads(raw) if len(raw) <= 128_000 else None
            if isinstance(candidate, dict):
                payload = candidate
        except (OSError, ValueError):
            pass
    greetings = payload.get("greetings")
    if not isinstance(greetings, dict):
        greetings = {}
    safe = {}
    for period in ("morning", "afternoon", "evening", "bedtime"):
        phrase = greetings.get(period)
        if isinstance(phrase, str) and 0 < len(phrase.strip()) <= 60 and all(c.isprintable() for c in phrase):
            safe[period] = phrase.strip()
    return {"greetings": safe, "recommendations": _rows(payload.get("recommendations"))}
