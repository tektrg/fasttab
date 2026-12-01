#!/usr/bin/env python3
"""Install the parklet-to-chief plugin into the theindie config root (~/.config/theindie, or
$THEINDIE_CONFIG_DIR) and print its approval hash.

    python3 dashboard/scripts/install-parklet-to-chief.py            # copy + print the sha256
    python3 dashboard/scripts/install-parklet-to-chief.py --enable   # also record consent

Enable = consent to this exact plugin.json (IndieLibKit spec/plugins "Trust model"): the hash goes
into plugins-enabled.json; any later manifest edit disables it until re-enabled. Re-run after a pull.
"""
import hashlib
import json
import os
import shutil
import sys
from datetime import datetime, timezone

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(os.path.dirname(HERE), "plugins", "parklet-to-chief")
PLUGIN_ID = "parklet-to-chief"


def main(argv):
    root = os.environ.get("THEINDIE_CONFIG_DIR") or os.path.expanduser("~/.config/theindie")
    dest = os.path.join(root, "plugins", PLUGIN_ID)
    os.makedirs(dest, exist_ok=True)
    for name in ("plugin.json", "forward.py"):
        shutil.copyfile(os.path.join(SRC, name), os.path.join(dest, name))
    os.chmod(os.path.join(dest, "forward.py"), 0o755)
    with open(os.path.join(dest, "plugin.json"), "rb") as f:
        sha = hashlib.sha256(f.read()).hexdigest()
    print(f"installed {dest}\nsha256 {sha}")
    if "--enable" in argv:
        path = os.path.join(root, "plugins-enabled.json")
        try:
            with open(path) as f:
                data = json.load(f)
        except (OSError, ValueError):
            data = {}
        if not isinstance(data, dict) or not isinstance(data.get("enabled"), dict):
            data = {"version": 1, "enabled": {}}
        data["enabled"][PLUGIN_ID] = {
            "sha256": sha, "enabledAt": datetime.now(timezone.utc).isoformat(timespec="seconds")}
        with open(path, "w") as f:
            json.dump(data, f, indent=2)
        print(f"enabled in {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
