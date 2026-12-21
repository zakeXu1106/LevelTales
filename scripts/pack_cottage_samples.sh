#!/bin/bash
# First run blender -b -t 4 -P scripts/render_samples.py from the repository root.
set -eu
export MAGICK_THREAD_LIMIT=2
folder=LevelTales/ReadAlongMedia/Cottage
for theme in 0 1 2 3; do
    for page in {0..7}; do
        file=sample$theme-$page.png
        case $page in
            0|1|4|7) x=4 ;;
            *) x=336 ;;
        esac
        actor=kid$((theme%3))
        case $theme in
            0) actor=stand0 ;;
            2) actor=stand2 ;;
            3) actor=spacesuit ;;
        esac
        layers=("$folder/$actor.png")
        if [[ $theme == 3 ]]; then layers+=("$folder/head0.png" "$folder/pilot.png"); fi
        convert "${STAGE_OUTPUT:-/tmp/stages}/$file" \( "${layers[@]}" -background none -flatten -resize 428x428 \) \
            -geometry "+$x+50" -composite -strip "$folder/$file"
    done
done
