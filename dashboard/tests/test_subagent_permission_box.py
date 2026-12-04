#!/usr/bin/env python3
"""A permission box raised by a SUBAGENT (header "<Tool> command · from the
<X> agent") has no `⏺ Tool(args)` receipt of its own: the tool comes from the
header, the command from the `│` rows, the hook's reason from the
"Hook PreToolUse:<Tool> requires confirmation" rows. A parent `⏺ Agent(...)`
line above the box must never be read as this box's command.
Run: python3 dashboard/tests/test_subagent_permission_box.py
"""
import json
import os
import sys

sys.path.insert(0, os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "server", "lib"))
import classify_pane as cp

FIXTURE = json.load(open(os.path.join(
    os.path.dirname(__file__), "fixtures", "permission-screens.json")))["cases"]

fail = 0


def check(name, got, want):
    global fail
    if got != want:
        print(f"FAIL {name}\n  want: {want!r}\n  got:  {got!r}")
        fail = 1
    else:
        print(f"PASS {name}")


REAL_CMD = ("cd /Users/trungluong/01_Project/AptusFit/.claude/worktrees/fe-ux159-exits/apps/mobile "
            "&& METRO_HOST=192.168.26.217:8082 SIM_QUEUE=0 E2E_NO_OPEN=1 bash .maestro/run-e2e.sh "
            "flows/ux159/exit_2_workout_save.yaml </dev/null 2>&1 | tail -4")
REAL_REASON = ("Swift build/test on the Pro (`.maestro/run-e2e.sh`): this can freeze the Mac for minutes. "
               "Allow to run it here, or deny and run it on the Air instead (`air-run`, or ssh trungs-air). [settings]")

real = cp.parse_permission_block(FIXTURE["subagent_hook_box_real"]["screen"].splitlines())
check("real capture: tool from header", real and real.get("tool"), "Bash")
check("real capture: command from the │ rows, wrap joined", real and real.get("detail"), REAL_CMD)
check("real capture: source agent", real and real.get("sourceAgent"), "general-purpose")
check("real capture: hook reason", real and real.get("hookReason"), REAL_REASON)
check("real capture: Yes/No only", real and [o["label"] for o in real["options"]], ["Yes", "No"])

parent = cp.parse_permission_block(FIXTURE["subagent_box_under_parent_agent_receipt"]["screen"].splitlines())
check("parent ⏺ Agent(...) above: not the parent's command",
      parent and (parent["tool"], parent["detail"], parent.get("sourceAgent")),
      ("Bash", "echo SUBAGENT_CMD", "general-purpose"))

broken = cp.parse_permission_block(FIXTURE["subagent_box_without_command_rows"]["screen"].splitlines())
check("subagent box with no │ command rows: no card (never the parent receipt)", broken, None)

mismatch = cp.parse_permission_block(FIXTURE["subagent_box_hook_names_other_tool"]["screen"].splitlines())
check("hook line names another tool than the header: no card", mismatch, None)

# Main-agent boxes are untouched: no sourceAgent/hookReason keys appear.
plain = cp.parse_permission_block(FIXTURE["plain_permission_box"]["screen"].splitlines())
check("plain box keeps its old shape", sorted(plain), ["cursorIndex", "detail", "options", "title", "tool"])

# No card is never "not blocked": the row still reads NEEDS_HUMAN.
for name in ("subagent_hook_box_real", "subagent_box_without_command_rows",
             "subagent_box_hook_names_other_tool"):
    check(f"{name}: still NEEDS_HUMAN", cp.classify(FIXTURE[name]["screen"])[0]
          if isinstance(cp.classify(FIXTURE[name]["screen"]), tuple)
          else cp.classify(FIXTURE[name]["screen"]), "NEEDS_HUMAN")

# Subagent Edit / Write boxes: header "<Edit|Create|Overwrite|Write> file ·
# from the <X> agent", the file path on the next row, the diff between the
# dashed rows. Same detail shape as the main agent's edit box (path + diff).
def parsed(name):
    return cp.parse_permission_block(FIXTURE[name]["screen"].splitlines())


edit = parsed("subagent_edit_box")
check("subagent Edit: tool/detail/agent, never the parent's line",
      edit and (edit["tool"], edit["detail"], edit.get("sourceAgent"), edit.get("hookReason")),
      ("Update", "dashboard/server/lib/classify_pane.py\n 12  def parse(x):\n 13 -    return None\n 13 +    return x",
       "general-purpose", None))
check("subagent Edit: options as drawn", edit and [o["label"] for o in edit["options"]],
      ["Yes", "Yes, allow all edits during this session (shift+tab)", "No"])

hooked = parsed("subagent_edit_box_with_hook")
check("subagent Edit + hook: reason joined",
      hooked and (hooked["tool"], hooked["detail"], hooked.get("sourceAgent"), hooked.get("hookReason")),
      ("Update", "src/app.ts\n 1 +const x = 1", "Explore", "Sentinel edit reason, wrapped over two rows."))

create = parsed("subagent_create_file_box")
check("subagent Write (create): tool Write, path + content",
      create and (create["tool"], create["detail"], create["title"], create.get("sourceAgent")),
      ("Write", "notes/new.md\n  1 # Title\n  2 body", "Do you want to create new.md?", "general-purpose"))

for name in ("subagent_edit_box_without_path", "subagent_edit_box_hook_names_other_tool",
             "subagent_edit_box_source_wrapped"):
    check(f"{name}: no card", parsed(name), None)
    c = cp.classify(FIXTURE[name]["screen"])
    check(f"{name}: still NEEDS_HUMAN", c[0] if isinstance(c, tuple) else c, "NEEDS_HUMAN")

# Main-agent edit box unchanged.
check("main-agent edit box unchanged", parsed("edit_confirmation_box"),
      FIXTURE["edit_confirmation_box"]["parse_permission_block"])

sys.exit(fail)
