#!/usr/bin/env bash
# Render raw/ captures into the finished media kit (VM, ffmpeg + shot-frame).
#   ./render.sh [all | recording switcher edge actions cover | reader iphone]   OUT=<dir> to change the target
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; cd "$HERE"
OUT="${OUT:-$HERE/../social/2026-12-mac-1.7}"; mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
TOKENS="$HERE/../../../IndieLibKit/ts/design-tokens/dist/tokens.json"
STEPS="${*:-all}"; [[ "$STEPS" == all ]] && STEPS="recording switcher edge actions cover"
FONT=/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf; FONT2=/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf
need() { [[ -s "raw/$1" ]] || { echo "render: raw/$1 missing (run ./shoot.sh first)" >&2; exit 1; }; }
j() { python3 -I -c "import json; d=json.load(open('$1')); $2"; }
tok() { j "$TOKENS" "print(d['colors']['$1']['dark'].lstrip('#'))"; }
FF=(ffmpeg -hide_banner -loglevel error -y)

for s in $STEPS; do case "$s" in
  recording)
    need recording.mov
    read -r T0 TL < <(j demo/stage.json "r=d['recording']; print(r['trim_start'], r['trim_length'])")
    "${FF[@]}" -ss "$T0" -t "$TL" -i raw/recording.mov -an -vf "fps=30,scale=1280:-2:flags=lanczos" \
      -c:v libx264 -preset slow -crf 26 -pix_fmt yuv420p -movflags +faststart "$OUT/fasttab-mac-command-bar.mp4"
    "${FF[@]}" -ss "$T0" -t "$TL" -i raw/recording.mov -vf \
      "fps=12,scale=720:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=128:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" \
      "$OUT/fasttab-mac-command-bar.gif" ;;
  switcher)
    need switcher.png
    "${FF[@]}" -i raw/switcher.png -vf "scale=1600:-2:flags=lanczos" "$OUT/fasttab-mac-switcher.png" ;;
  edge|actions)
    need "$s.png"
    "${FF[@]}" -i "raw/$s.png" -vf "scale=1600:-2:flags=lanczos" "$OUT/fasttab-mac-$s.png" ;;
  reader)
    need reader.png
    "${FF[@]}" -i raw/reader.png -vf "scale='min(1600,iw)':-2:flags=lanczos" "$OUT/fasttab-mac-reader.png" ;;
  iphone)
    need switcher.png; need iphone.png
    mapfile -t CAP < <(j demo/cover.json "print('\n'.join(d['captions']))")
    shot-frame --combine raw/switcher.png raw/iphone.png --caption "${CAP[0]}" --caption "${CAP[1]}" \
      -o "$OUT/fasttab-mac-iphone-control.png" ;;
  cover)
    need switcher.png
    BG="$(tok "$(j demo/cover.json "print(d['background'])")")"; TX="$(tok "$(j demo/cover.json "print(d['text'])")")"
    AC="$(tok "$(j demo/cover.json "print(d['accent'])")")"
    H="$(j demo/cover.json "print(d['headline'])")"; SUB="$(j demo/cover.json "print(d['subline'])")"
    printf '%s' "$H" > raw/.headline; printf '%s' "$SUB" > raw/.subline
    "${FF[@]}" -f lavfi -i "color=c=0x$BG:s=1920x1080" -i raw/switcher.png -filter_complex \
      "[1]scale=1500:-2:flags=lanczos[s];[0][s]overlay=(W-w)/2:300,crop=1920:1080:0:0,
       drawbox=x=(iw-120)/2:y=72:w=120:h=6:color=0x$AC:t=fill,
       drawtext=fontfile=$FONT:textfile=raw/.headline:fontcolor=0x$TX:fontsize=78:x=(w-text_w)/2:y=110,
       drawtext=fontfile=$FONT2:textfile=raw/.subline:fontcolor=0x$TX@0.75:fontsize=36:x=(w-text_w)/2:y=215" \
      -frames:v 1 "$OUT/fasttab-mac-cover-16x9.png"
    rm -f raw/.headline raw/.subline ;;
  *) echo "render: unknown step $s" >&2; exit 2 ;;
esac; echo "rendered $s"; done
ls -la "$OUT"
