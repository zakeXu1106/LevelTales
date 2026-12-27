#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
v="$HOME/Downloads/LevelTales-Yunxia-7/.venv"
if [ ! -x "$v/bin/python" ]; then python3 -m venv "$v"; fi
if ! "$v/bin/python" -c 'import imageio_ffmpeg, edge_tts' 2>/dev/null; then
    "$v/bin/python" -m pip install edge-tts==7.4.3 imageio-ffmpeg==0.6.0
fi
exec "$v/bin/python" server/personal_speech.py
