#!/usr/bin/env bash
# build/site-demo/frames -> site/assets (mp4 + poster + gif, light/dark screenshots)
set -euo pipefail
cd "$(dirname "$0")/../.."
F=build/site-demo/frames; OUT=site/assets
LIGHT=f2f0eb; DARK=1c1c1a   # sidebar colours, used to paint over stray grey window buttons
dots() { echo "drawbox=x=$((8 * $1)):y=0:w=$((70 * $1)):h=$((9 * $1)):color=0x$2:t=fill"; }
for d in "$F"/*/; do
  [ -f "$d/list.txt" ] || continue
  n=$(basename "$d")
  ffmpeg -loglevel error -y -f concat -i "$d/list.txt" -vf "$(dots 1 $LIGHT),fps=30,crop=trunc(iw/2)*2:trunc(ih/2)*2,format=yuv420p" -c:v libx264 -crf 24 -preset slow -movflags +faststart "$OUT/demo-$n.mp4"
  ffmpeg -loglevel error -y -i "$d/00000.bmp" -vf "$(dots 1 $LIGHT)" -q:v 3 "$OUT/demo-$n-poster.jpg"
  ffmpeg -loglevel error -y -i "$OUT/demo-$n.mp4" -vf "fps=10,scale=960:-1:flags=lanczos,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" "$OUT/demo-$n.gif"
  echo "encoded $n"
done
for n in week month day editor palette findtime; do
  for a in light dark; do
    [ -f "$F/$n-$a.png" ] || continue
    c=$LIGHT; [ $a = dark ] && c=$DARK
    ffmpeg -loglevel error -y -i "$F/$n-$a.png" -vf "$(dots 2 $c),scale=2000:-2:flags=lanczos" -q:v 3 "$OUT/$n-$a.jpg"
  done
done
