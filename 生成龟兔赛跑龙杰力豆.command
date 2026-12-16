#!/bin/bash
set -eu
cd "$(dirname "$0")"
export PYTHONUTF8=1
if ! grep -q 'longjielidou_v3' server/race_narration.py; then
  echo '请从新版完整源码目录运行，旧版生成器不支持龙杰力豆。'
  exit 1
fi
if [[ ! -f LevelTales/ReadAlongMedia/Approved/8a42dc0e-23af-57af-ad78-8a7570b3fab2/book-alternate/manifest.json ]]; then
  deps="$HOME/Library/Application Support/LevelTales/SpeechTools"
  export PYTHONPATH="$deps"
  if ! /usr/bin/python3 -c 'import websocket' 2>/dev/null; then
    /usr/bin/python3 -m pip install --disable-pip-version-check --target "$deps" 'websocket-client==1.8.0'
  fi
fi
/usr/bin/python3 -m server.race_narration --voice longjielidou_v3
open -R docs/audio/tortoise-jielidou.m4a
