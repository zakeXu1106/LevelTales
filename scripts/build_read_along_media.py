"""Build original read-along art and timed local speech from the source catalog.

Requires espeak-ng, Pillow, ffmpeg and ffprobe. No network calls.
"""
import io
import json
import re
import subprocess
import wave
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parents[1]
MEDIA = ROOT / "LevelTales" / "ReadAlongMedia"
COLORS = {
    "rabbit": ("#1c2642", "#92a4aa", "#dad3cb"),
    "water": ("#dbede3", "#5d9487", "#355a67"),
    "beaver": ("#cee5e9", "#6498a4", "#885743"),
    "star": ("#272741", "#735979", "#e9b46c"),
    "cat": ("#f4ddbb", "#b77d5c", "#bf6254"),
}


def illustration(destination, theme, page):
    sky, ground, ink = COLORS[theme]
    image = Image.new("RGB", (720, 450), sky)
    draw = ImageDraw.Draw(image)
    draw.ellipse((520 - page * 13, 43 + page * 3, 621 - page * 13, 144 + page * 3), fill="#ffd997")
    for index in range(6):
        x = (93 + index * 105 + page * 31) % 700
        y = 40 + (index * 53) % 155
        draw.ellipse((x, y, x + 7, y + 7), fill="#fff4d5")
    draw.ellipse((-240, 272, 790, 714), fill=ground)
    draw.ellipse((210, 310, 970, 610), fill=ground)
    x = 126 + page * 38
    y = 217 + (page % 3) * 13
    if theme == "rabbit":
        draw.ellipse((x + 23, y - 91, x + 58, y + 3), fill=ink)
        draw.ellipse((x + 63, y - 112, x + 98, y - 1), fill=ink)
    if theme == "cat":
        draw.polygon([(x + 4, y + 20), (x + 10, y - 40), (x + 53, y + 9)], fill=ink)
        draw.polygon([(x + 61, y + 10), (x + 101, y - 40), (x + 109, y + 28)], fill=ink)
    if theme == "beaver":
        draw.ellipse((x - 60, y + 43, x + 35, y + 80), fill=ink)
        for ripple in range(3):
            draw.arc((x - 115, 326 + 15 * ripple, x + 225, 393 + 15 * ripple), 0, 180, fill="#d7f1ee", width=4)
    if theme == "star":
        for offset in (10, 70, 130):
            star_x = x + offset
            draw.polygon([(star_x, 113), (star_x + 6, 133), (star_x + 26, 134),
                          (star_x + 9, 146), (star_x + 14, 165), (star_x, 155),
                          (star_x - 14, 165), (star_x - 9, 146), (star_x - 26, 134),
                          (star_x - 6, 133)], fill=ink)
    if theme == "water":
        for offset in (4, 54, 104):
            drop_x = x + offset
            draw.ellipse((drop_x, 137, drop_x + 27, 161), fill="#b0d9e3")
            draw.polygon([(drop_x + 13, 121), (drop_x, 148), (drop_x + 27, 148)], fill="#b0d9e3")
    draw.ellipse((x, y - 8, x + 115, y + 96), fill=ink)
    for eye in (33, 77):
        draw.ellipse((x + eye, y + 34, x + eye + 8, y + 42), fill="#182227")
    draw.arc((x + 43, y + 44, x + 68, y + 64), 15, 159, fill="#182227", width=4)
    image.save(destination, optimize=True, quality=83)


def speech(sentences, locale, destination):
    offsets, frames = [], []
    rate = 22050
    for text in sentences:
        data = subprocess.check_output([
            "espeak-ng", "--stdout", "-v", "cmn" if locale == "zh-CN" else "en-us",
            "-s", "140", text,
        ])
        with wave.open(io.BytesIO(data)) as audio:
            assert audio.getframerate() == rate and audio.getsampwidth() == 2 and audio.getnchannels() == 1
            chunk = audio.readframes(audio.getnframes())
        offsets.append(sum(map(len, frames)) // 2 / rate)
        frames.append(chunk)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "s16le", "-ar", str(rate), "-ac", "1",
                    "-i", "pipe:0", "-c:a", "aac", "-b:a", "48k", str(destination)],
                   input=b"".join(frames), check=True)
    return offsets, audio_duration(destination)


def audio_duration(filename):
    return float(subprocess.check_output([
        "ffprobe", "-v", "error", "-show_entries", "format=duration",
        "-of", "default=noprint_wrappers=1:nokey=1", str(filename),
    ]))


def build():
    path = ROOT / "seed" / "read_along_source.txt"
    books = []
    for index, block in enumerate(path.read_text().strip().split("\n\n"), 1):
        header, *lines = block.splitlines()
        language, title, category, age, theme = header.split("|")
        book_id = f"63b8939c-185b-44d5-8c1e-8b847962{index:04x}"
        version = f"63b8939c-185b-44d5-8c1e-8b847963{index:04x}"
        folder = MEDIA / str(index)
        folder.mkdir(parents=True, exist_ok=True)
        pages = []
        for page, line in enumerate(lines, 1):
            sentences = re.findall(r"[^。！？.!?]+[。！？.!?]", line)
            sentences = [sentence.strip() for sentence in sentences]
            assert sentences, line
            audio = f"{index}/{page}.m4a"
            art = f"{index}/{page}.jpg"
            timings, duration = speech(sentences, language, MEDIA / audio)
            illustration(MEDIA / art, theme, page)
            pages.append({"sentences": sentences, "starts": timings, "audio": audio, "art": art, "duration": duration})
        books.append({"id": book_id, "versionID": version, "title": title, "language": language,
                      "category": category, "ageBand": age, "source": "小芽英语原创",
                      "voiceId": "device-v1", "pages": pages})
    catalog = ROOT / "seed" / "read_along.json"
    if catalog.exists():
        books.extend(book for book in json.loads(catalog.read_text()) if book.get("longBedtime"))
    catalog.write_text(json.dumps(books, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    build()
