#!/usr/bin/env bash
# Decode ios-design-shots-air.sh output into PNGs, plus one before|after strip per screen/mode
# (needs python3 + Pillow; skipped without it).  usage: ios-design-shots-decode.sh shots.txt <out dir>
set -euo pipefail
in="$1"; out="$2"; mkdir -p "$out"
python3 - "$in" "$out" <<'PY'
import base64, os, re, sys
src, out = sys.argv[1], sys.argv[2]
name, buf = None, []
for line in open(src, errors="ignore"):
    m = re.match(r"==SHOT (.+)==$", line.strip())
    if m: name, buf = m.group(1), []; continue
    if line.strip() == "==END==" and name:
        open(os.path.join(out, name + ".png"), "wb").write(base64.b64decode("".join(buf))); name = None; continue
    if name: buf.append(line.strip())
try:
    from PIL import Image
except ImportError:
    sys.exit(0)
for f in sorted(os.listdir(out)):
    if not f.endswith("-before.png"): continue
    a = os.path.join(out, f); b = a.replace("-before.png", "-after.png")
    if not os.path.exists(b): continue
    A, B = Image.open(a), Image.open(b)
    s = Image.new("RGB", (A.width + B.width + 24, max(A.height, B.height)), (128, 128, 128))
    s.paste(A, (0, 0)); s.paste(B, (A.width + 24, 0))
    s.save(a.replace("-before.png", "-compare.png"))
PY
ls "$out"
