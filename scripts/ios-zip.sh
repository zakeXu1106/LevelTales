#!/usr/bin/env bash
# Package the committed offline Xcode project, without server fixtures or documentation.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
sha=$(git rev-parse --short HEAD)
out="${1:-/tmp/LevelTales-iOS-$sha.zip}"
git archive --format=zip -9 --prefix="LevelTales-$sha/" -o "$out" HEAD -- LevelTales LevelTales.xcodeproj LevelTalesTests seed docs/21-专属童声.md scripts/Bailian-Mac.command server/personal_speech.py
unzip -tq "$out"
du -h "$out"
