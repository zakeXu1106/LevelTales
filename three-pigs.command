#!/bin/bash
set -eu
cd "$(dirname "$0")"
export PYTHONUTF8=1
export PYTHONPATH="$HOME/Library/Application Support/LevelTales/SpeechTools"
if [[ ! -f server/three_pigs.py ]]; then
  echo "请解压新版完整项目，并在项目根目录运行。"
  exit 1
fi
python3 -m server.three_pigs "$@"
