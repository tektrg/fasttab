# dashboard/

The agent-supervision dashboard: a stdlib-only Python HTTP server that polls herdr panes (local + configured remote machines over ssh), classifies each pane's screen, and serves a JSON/SSE API plus a React/Vite SPA (`ui/`). Consumers: AgentBar (`Sources/AgentBar`, see its `AGENTS.md`), the phone web remote, and projects' MCP tools.

- **Entry points**: `server/chief-dashboard-server.py` (routes), `server/lib/` (one module per concern; module docstrings are the reference), `server/REMOTE.md` (remote listener security).
- **Config/state**: `~/.config/agent-dashboard/config.json` (copy `config.example.json`; missing = defaults), state in `~/Library/Application Support/agent-dashboard/` (overrides `CHIEF_DASHBOARD_CONFIG_HOME` / `CHIEF_DASHBOARD_STATE_HOME`, see `server/lib/dashboard_config.py`).
- **Run**: `scripts/restart.sh` (production: relaunches in the herdr pane labelled `chief-dashboard-server`; `--dry-run` prints the plan). Test instance: gotcha 1.
- **Test**: no pytest; each file prints `PASS`/`FAIL` and exits non-zero on failure: `for f in tests/test_*.py; do python3 "$f" || echo "FAILED: $f"; done`. Judge by exit code (`test_chief_dashboard_views.py` prints a "FAIL-OPEN" heading that is not a failure). Stdlib only; `dashboard/.venv/` if a real dependency is ever needed.
- **Account pool / `ccproxy` / claude-router (:4720)**: how it works lives in the global CLAUDE.md § Claude accounts; only traps are here (gotchas 35–37).

## Gotchas

### Ports, processes, machines
1. **4711 and 4712 are the LIVE production instance** (4711 loopback main listener, 4712 its remote listener when remote access is on). Never POST to either (a write types real keystrokes into real panes) and never `restart.sh --port 4712` (kills the live remote listener). Test servers: `CHIEF_DASHBOARD_PORT=4713+` (or `restart.sh --port 4713 --detached`) with throwaway `CHIEF_DASHBOARD_STATE_HOME` AND `CHIEF_DASHBOARD_CONFIG_HOME` (else it opens the live board db — `_init_db()` writes — and may bind 4712). GETs against 4711 are fine.
2. **Restart only by port ownership** (`scripts/restart.sh`: `lsof` + argv check), never `pkill -f <name>` (kills every same-named instance on any port).
3. **Keep-alive on the Pro** = launchd `com.agentbar.dashboard-watchdog` running THIS repo's `scripts/chief-dashboard-watchdog.py` every 60s (restarts in herdr pane `CHIEF_DASHBOARD_PANE`, set in the plist). SideApp's `scripts/chief-dashboard-*.py` are stale copies with no LaunchAgent: never start them. `scripts/parity-check.py` (4711 vs 4712 as two servers) is obsolete — 4712 is now the same process's remote listener.
4. **Never expose 4711 beyond localhost** (no auth; writes only reject a foreign `Origin`). Phone access goes only through the opt-in remote listener behind `tailscale serve`; read `server/REMOTE.md` first.
5. **An early refusal with an unread request body must close the connection** (`Handler.end_headers`): keep-alive would parse the leftover body as a second, attacker-written request. Interim `100 Continue` is exempt.
6. **ssh `ConnectTimeout` does not cover DNS.** When Tailscale DNS dies each ssh hangs ~30s and request threads pile up until `/api/state` hangs. Every remote call goes through `chief_dashboard_herdr._run_over_ssh` (per-machine circuit breaker), never a bare ssh; tests that trip it call `herdr.reset_breakers()`. `ssh trungs-air true` taking 30s then "Could not resolve hostname" = Tailscale, not the dashboard.
7. **launchd PATH is bare**: node/CLI paths in config (e.g. `transcribe.nodePath`) must be absolute.
8. Remote homes differ (Air user `dev2`, Pro `dev`): persona folders on the other Mac compare `~`-relative, and remote starts resolve `~/...` on the target.

### Claude Code TUI (keystrokes into panes)
9. **In the `/model` picker press `s`, never Enter or a digit**: Enter / a row digit / `/model <arg>` SAVE that model as the global default (`~/.claude/settings.json`). `herdr pane run` already presses Enter, so `/model` must not get the message path's extra `send-keys enter` (it would land in the open picker). Match rows by text, never number; the "Switch model?" dialog appears only when the prompt cache is warm.
10. **No blind Esc**: Esc on a busy turn interrupts it, and two Escs in a row open Claude's rewind menu. Esc only after a read shows the picker/dialog (`compact_jobs._Runner.picker_phase` / `escape_out`).
11. **The new-session placeholder `Try "…"` counts as an empty prompt** (herdr reads dim text as plain): `_input_box`, `_PLACEHOLDER_RE`.
12. A fresh folder-trust dialog defaults to "No, exit" and ignores digits: never blind-Enter.
13. While a compact job runs, other sends to that row get 409 `compact-running`, and answers only while `inPicker` (a permission prompt raised during a 10-min idle wait must stay answerable). Composer parity with Swift `CompactDraft` is tested in `ui/src/__tests__/compact-composer.test.tsx` — change both together; shared contract `.claude/compact-api-contract.md` in the main checkout (gitignored).

### Hooks and Claude sessions
14. **Hook answer bridge holds a prompt only while an answer surface is connected**: AgentBar (`X-AgentBar: 1`, 10s → register `ignored`, 15s → pending released), the SPA stream opened with `?answerSurface=web` (keep that param in `ui/src/api.ts`; an old cached PWA or curl without it never counts), or a registered APNs device when `apns.json` exists (then prompts are held even with AgentBar closed). A backgrounded iOS PWA drops its stream.
15. **Never hold a terminal-CLI subagent (`agent_id`) or `claude -p` prompt**: Claude shows those only AFTER every hook returns, so holding them stalled the agent. **Claude Desktop subagent prompts ARE held**: Desktop (`--permission-prompt-tool=stdio`) shows them ("From a subagent") while hooks run (Claude Code 2.1.335 source). One switch: `session_prompt_state.SUBAGENT_PROMPT_SHOWING_ENTRYPOINTS`. A held prompt lives `HOOK_LIFETIME_SEC` (7 days); after it the Desktop row only gets the red "Answer in Claude" chip.
16. **First decision wins, and the hook is never told when answered elsewhere** — the store infers it from the session file, pid, or `/wait` silence. A killed hook's `/wait` keeps looping server-side, so answers check `hookPid`.
17. The hook ignores `HTTP_PROXY` on purpose (urllib would route 127.0.0.1 through a proxy). It fails open (exit 0, no stdout).
18. **Trace a hook through a wrapper with `printf '%s'`, never `echo`** (sh's echo expands `\n` and corrupts the JSON). Under `claude --setting-sources project` an "always allow" is written to `settings.local.json` but not re-read: a test artifact, not a bug. Simulate AgentBar: `curl -sN -H 'X-AgentBar: 1' localhost:4713/api/events > /dev/null`.
19. **Hook installed on the Pro only, by hand** (`~/.claude/settings.json` `PermissionRequest`, timeout 604800 = `HOOK_LIFETIME_SEC`; never above ~2,100,000: JS timers overflow at 24.8 days); removed from the Air (Pro can't match Air sessions; tunnel hit :4712 → 401).
20. **Peer inbox is undocumented** (`session_inbox.py`, measured Claude Code 2.1.283, `peerProtocol: 1`; anything else refused): resolve by session id on every send (a Desktop resume starts a new pid); Claude writes the key BEFORE `startedAt` (up to 12s); non-string `content` is silently dropped (images = path in text); slash commands arrive as plain text (refused); the session treats it as a peer that cannot approve permissions.
21. **A Desktop inbox send can be "accepted" and never land** (Desktop holds an idle session asleep with the inbox open): `desktop_wake.deliver_live_desktop` confirms the text in the transcript, else wakes via deep link and resends once, else `NOT_LANDED`.
22. **Claude Desktop facts**: last activity = session file `lastActivityAt`, not transcript or file mtime (loading a session appends lines). The running Desktop on the Pro uses `--user-data-dir=~/.claude-instances/work`; `~/Library/Application Support/Claude` is another, older account. `claude://code/continue?session=local_…` opens an existing session (from app.asar, not exercised live). `~/.claude/sessions/<pid>.json` `procStart` is UTC.

### OpenCode / Codex
23. Setup: `python3 dashboard/integrations/install.py install` (the only installer), then in Codex choose **"Trust all"** once on the hooks review, then restart the dashboard, every OpenCode and every Codex (they load plugins/hooks at start). An OpenCode row saying the plugin is "out of date" = re-install + restart OpenCode.
24. **OpenCode has no TCP listener** by default (`serverUrl` :4096 is a placeholder), so the plugin long-polls the dashboard for jobs (`tui_jobs.py`); the poll needs header `X-AgentBar-Relay` (a web page can't add it without CORS preflight).
25. **Codex hold**: while the permission hook runs the TUI draws NO prompt, so a held prompt can't be answered in the terminal until the hold ends (`AGENTBAR_CODEX_HOLD_SEC`). Codex fails closed on `updatedInput`/`updatedPermissions`: no "always allow". Codex Enter after a re-read can still race a permission box (accepted).
26. **`codex queue` is not used** although it works: not on PATH (inside ChatGPT.app, alpha), talks to one `CODEX_HOME`'s daemon (version skew unknowable), no prompt-open check.
27. Screen quirks: OpenCode's question picker REPLACES its prompt box; a narrow OpenCode footer cuts `15.3K (1%)` to `15.3K (1%`; Codex shows no context % (use rollout `token_count`); permission-box wording for both is a guess.

### Cross-repo and external coupling
- **UI colors/fonts come from `@tektrg/design-tokens`** (`file:` dep on the sibling `IndieLibKit/ts/design-tokens`; source `IndieLibKit/tokens/indie.tokens.json`). Change a value there, rebuild it, then `bun install` here (the dep is copied, not live). `ui/src/index.css` only aliases `--indie-*`; raw hex/rgb anywhere in `ui/src` fails `no-raw-colors.test.ts`.
28. **`server/lib/agent_tree.py` is a verbatim copy of SideApp's `scripts/lib/agent_tree.py`** (both write `~/.claude/agent-tree.json`, prune rules must match). `tests/test_agent_tree_upstream_parity.py` fails on drift: sync by copying SideApp's file, never edit this copy. Desktop chief merging goes in `agent_tree_desktop.py`. Upstream tests are ported by hand.
29. **`GET /api/deliver/pass` must stay byte-compatible** with SideApp's: its chief calls it (`chief_pass` MCP tool) at the start of every supervision round.
30. **Jev routing duplicates Swift**: `tests/test_jev_route.py` reads `Sources/AgentBar/Routing/OpenRouterJevClient.swift` and fails on drift. Key lives in `~/.config/agent-dashboard/openrouter-key` (0600); AgentBar's Keychain copy is unreadable here.
31. Personas registry is `~/.config/agentbar/personas.json` (NOT `agent-dashboard/`); the dashboard is its only writer (`persona_registry_edit.py`).
32. **Persona start shell readiness is a heuristic** (any output counts): an rc file that reads the keyboard can swallow the `claude` line while the endpoint says ok. A session started seconds ago by someone else is not yet seen by the resume guard.
33. Only `projectRoots[0]` is consulted, except `chief_pass`'s per-root script lookup. The Digital chief (`work-shared/digital`) keeps `wake: off` until its own cron is removed (else two check-ins per slot).
34. **mdly is coupled by config only**: mdly posts `app: "mdly"` events to `/api/hooks/event` (`app_hook_events.py`; agent-relay types them into the pane). Its URL lives in mdly's `~/Library/Application Support/mdly/agent-hook/webhook.json`; contract in mdly `packages/cli/README.md`: change both together.

### Accounts (pool, router)
35. **Pool login (`cliproxyapi -claude-login`)**: switch the browser to the new account FIRST, or it re-saves the old one.
36. **Air `ccproxy` runs a COPY** in `~/.local/share/ccproxy/` (Air's `main` diverges). Refresh on the Air: `git fetch pro main && git archive pro/main dashboard/scripts/claude-launch.py dashboard/server/lib | tar -x -C ~/.local/share/ccproxy`. Router remote bind = the Pro's Tailscale IP only, never `0.0.0.0`.
37. Account rotation types the ccproxy launcher (`python3 …/claude-launch.py --dangerously-skip-permissions --resume <id>`, the alias's expansion), not a hand-built `claude`. The launcher picks the account and copies the transcript into it (`ensure_transcript`), so the rotator's own pick is only for refusals and the log. `loggedIn` is presence only (an expired token reads true).

### Misc
38. **SpeechToDo CLI ignores audio it didn't create** ("unowned"): each voice job writes `<file>.speechtodo-owner-pending.json` beside the copy (`voice_transcription.py`).
39. **Mermaid in the SPA**: real mermaid renders empty under happy-dom and its `WheelEvent` drops `ctrlKey`/`clientX` — check diagrams and zoom by hand. The phone vaul sheet is a modal Radix Dialog; the portalled zoom overlay must stop focus/Esc/pointerdown from reaching Radix and force `pointer-events: auto` (`MermaidZoomOverlay.tsx`).

### Parklet → chief
40. **The plugin (`plugins/parklet-to-chief/forward.py`) only forwards to the server**: dedupe and wake need server state, so never move logic into it.
41. **Re-run `scripts/install-parklet-to-chief.py --enable` after any `plugin.json` change**: Parklet approves the plugin by the file's sha256, and a stale hash silently disables it.
42. **Nothing arrives unless Parklet has "Send events to Agent Bar" and AI Access on** (Parklet Settings; the owner flips them, never an agent). Session mappings send nothing 00:00–07:00 (queued till 07:00); legacy chief mappings still write the inbox then, without a wake.
43. **Session targets match by row label + checkout folder name**: renaming a herdr tab breaks the mapping silently (notes queue as "target not running", expire after 3 days). Remote note files ride in one ssh command string, so they are cut at 100 KB.
