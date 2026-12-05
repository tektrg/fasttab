#!/usr/bin/env bash
# Fails unless every FastTab app that talks to CloudKit declares the SAME iCloud environment.
# Development and Production are separate databases: a phone and a Mac on different ones never
# see each other ("Mac offline", 2026-12-05). Sources checked:
#   ios/project.yml (entitlements + FastTabCloudKitEnvironment Info key, the source of truth;
#   xcodegen writes the .entitlements files from it), the generated iOS .entitlements files,
#   and the Mac app's scripts/FastTab.entitlements.
# Usage: scripts/check-cloudkit-env.sh [repo root]   (python3 only; runs on macOS and Linux)
set -euo pipefail
root="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
python3 -I - "$root" <<'PY'
import plistlib, re, sys, pathlib
root = pathlib.Path(sys.argv[1])
KEY = "com.apple.developer.icloud-container-environment"
found = []  # (source, value)

yml = (root / "ios/project.yml").read_text()
for m in re.finditer(r"^\s*" + re.escape(KEY) + r":\s*(\S+)", yml, re.M):
    line = yml.count("\n", 0, m.start()) + 1
    found.append((f"ios/project.yml:{line}", m.group(1)))
for m in re.finditer(r"^\s*FastTabCloudKitEnvironment:\s*(\S+)", yml, re.M):
    line = yml.count("\n", 0, m.start()) + 1
    found.append((f"ios/project.yml:{line} (Info key)", m.group(1)))

for rel in ["ios/FastTabMobile/FastTabMobile.entitlements",
            "ios/FastTabShare/FastTabShare.entitlements",
            "ios/FastTabWidgets/FastTabWidgets.entitlements",
            "scripts/FastTab.entitlements"]:
    p = root / rel
    if not p.exists():
        continue
    d = plistlib.loads(p.read_bytes())
    if "CloudKit" in d.get("com.apple.developer.icloud-services", []):
        found.append((rel, d.get(KEY, "<missing>")))

info = root / "ios/FastTabMobile/Info.plist"
if info.exists():
    found.append(("ios/FastTabMobile/Info.plist (FastTabCloudKitEnvironment)",
                  plistlib.loads(info.read_bytes()).get("FastTabCloudKitEnvironment", "<missing>")))

if not any(s.startswith("scripts/") for s, _ in found) or not any("project.yml" in s for s, _ in found):
    print("check-cloudkit-env: FAIL, could not find both the iPhone and Mac declarations", file=sys.stderr)
    sys.exit(1)
values = {v for _, v in found}
if len(values) != 1 or "<missing>" in values:
    print("check-cloudkit-env: FAIL, iPhone and Mac must use the same iCloud environment:", file=sys.stderr)
    for s, v in found:
        print(f"  {v:12} {s}", file=sys.stderr)
    sys.exit(1)
print(f"check-cloudkit-env: OK, all {len(found)} declarations use {values.pop()}")
PY
