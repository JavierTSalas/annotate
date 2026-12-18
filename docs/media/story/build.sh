#!/bin/sh
# Makes docs/media/annotate-story.mp4 from this folder: pictures, sound, one file.
#
#   CUES=<folder> ./build.sh        CUES holds the 6 cues of the app: annotate cues export --out <folder>
#
# Needs: node with playwright (Chromium), python3 with numpy and scipy, ffmpeg, the fonts Inter and JetBrains Mono.
set -eu
cd "$(dirname "$0")"
: "${CUES:?Set CUES to the folder of: annotate cues export --out <folder>}"
WORK="${WORK:-$(mktemp -d)}"
OUT="${OUT:-../annotate-story.mp4}"

node render.cjs "$WORK/frames" "${WORKERS:-4}"
python3 mix.py timeline.js "$CUES" "$WORK/mix.wav"

# The loudness goes to -14 LUFS with a plain gain. A limiter holds the peaks under -1.5 dBFS.
I=$(ffmpeg -hide_banner -nostats -i "$WORK/mix.wav" -af ebur128 -f null - 2>&1 | tail -12 | awk '/I:/{print $2}')
GAIN=$(python3 -c "print(round(-14 - ($I), 2))")
ffmpeg -v error -y -framerate 60 -i "$WORK/frames/f%05d.jpg" -i "$WORK/mix.wav" \
  -af "volume=${GAIN}dB,alimiter=limit=0.8:level=false:attack=3:release=60" \
  -c:v libx264 -preset slower -crf "${CRF:-23}" -tune animation -pix_fmt yuv420p \
  -colorspace bt709 -color_primaries bt709 -color_trc bt709 -movflags +faststart \
  -c:a aac -b:a 160k -shortest "$OUT"
ffmpeg -v error -y -i "$WORK/frames/f01734.jpg" -vf scale=1280:-2 -q:v 3 ../annotate-story-poster.jpg
echo "Made $OUT"
