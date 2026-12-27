#!/bin/bash
# First run blender -b -t 4 -P scripts/render_samples.py from the repository root.
set -eu
export MAGICK_THREAD_LIMIT=2
folder=LevelTales/ReadAlongMedia/Cottage
mkdir -p server/fixtures/cottage
for theme in 0 1 2 3; do
    for page in {0..7}; do
        file=sample$theme-$page.png
        case $page in
            0|1|4|7) x=4 ;;
            *) x=336 ;;
        esac
        case $theme in
            0) kid=0; suit=0 ;;
            1) kid=1; suit=4 ;;
            2) kid=2; suit=7 ;;
            3) kid=0; suit=7 ;;
        esac
        layers=("$folder/v5/body$suit.png" "$folder/v5/feet$suit.png" "$folder/v5/head$kid-$suit.png")
        convert "${STAGE_OUTPUT:-/tmp/stages}/$file" \( "${layers[@]}" -background none -flatten -resize 428x428 \) \
            -geometry "+$x+50" -composite -strip -quality 85 "server/fixtures/cottage/${file%.png}.jpg"
    done
done
