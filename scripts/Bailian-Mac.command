#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
iface=$(networksetup -listallhardwareports | awk '/Hardware Port: (Wi-Fi|AirPort)/ {getline;print $2;exit}')
host=${1:-$(ipconfig getifaddr "${iface:-en0}" || true)}
if [ -z "$host" ]; then echo '请连接家庭 Wi-Fi 或在命令后指定 Mac 的局域网 IPv4 地址'; exit 1; fi
v="$HOME/Library/Application Support/LevelTales/bailian"
if [ ! -x "$v/bin/python" ]; then python3 -m venv "$v"; fi
if ! "$v/bin/python" -c 'import imageio_ffmpeg, websocket, certifi' 2>/dev/null; then
    "$v/bin/python" -m pip install websocket-client==1.8.0 imageio-ffmpeg==0.6.0 certifi
fi
exec "$v/bin/python" server/personal_speech.py "$host"
