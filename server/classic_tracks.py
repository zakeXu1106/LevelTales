"""Prepare missing bundled child narrations. Dry run unless explicitly confirmed."""
import argparse
import json
import os
from . import race_narration as race


def catalogue():
    path = race.ROOT / "LevelTales/ReadAlongMedia/Classics/stories.json"
    return [b for b in json.loads(path.read_text()) if b.get("onShelf", True)]


def pending():
    for book in catalogue():
        version = book["versionID"]
        text = "\n".join(p["sentences"][0] for p in book["pages"])
        for voice, slot in [(race.VOICE, "book-default"), (race.JIELIDOU, "book-alternate")]:
            dest = race.DEST.parent.parent / version / slot
            if not race.installed(dest, voice, version, race.sha(text.encode()), len(book["pages"])):
                yield book, voice, dest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--confirm-paid-synthesis", action="store_true")
    parser.add_argument("--retry-uncertain", action="store_true", help="仅在核对过账单后使用")
    args = parser.parse_args()
    jobs = list(pending())
    for book, voice, _ in jobs:
        print(book["title"], race.NAMES[voice], len(book["pages"]), "页")
    print("缺少", len(jobs), "条整书音轨")
    if not jobs or not args.confirm_paid_synthesis:
        return
    key = os.environ.get("DASHSCOPE_API_KEY", "").strip()
    if not key:
        raise SystemExit("服务端尚未设置 DASHSCOPE_API_KEY")
    root = race.ROOT / ".leveltales-local/classic-audio"
    for book, voice, destination in jobs:
        fetch = race.live_fetch(key, voice, book["language"][:2], race.rate_for(book["versionID"]))
        race.build(root, destination, root / (book["versionID"] + "-" + voice + ".m4a"),
                   fetch, voice=voice, book=book, retry_uncertain=args.retry_uncertain)


if __name__ == "__main__":
    main()
