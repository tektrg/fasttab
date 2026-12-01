# AgentBar — agent notes

Native Mac agent switcher (⌥Tab panel) over the **agent dashboard** (`dashboard/`, this repo, `127.0.0.1:4711`). Separate app/target from FastTab; shares IndieLibKit (`IndieCommandBar`, `IndieAgentSessions`, `IndieEdgeReveal`, `IndieSavedViews`). Edits stay in `Sources/AgentBar` + `Tests/AgentBarTests`; `FastTab` / `IndieCommandBar` diffs must be empty unless the task says otherwise.

- **Build**: `scripts/build-agentbar-app.sh` → `dist/AgentBar.app`, after every change. Own defaults domain `com.trungluong.AgentBar`, unsandboxed.
- **Test**: `swift test --filter AgentBarTests`. Full-suite runs flake under load: re-run a failing test alone before believing it.
- **Entry points**: `AgentBarCoordinator` (app wiring), `List/AgentPanelModel` (panel state + actions), `Status/DashboardStatusSource` (all dashboard I/O). Dashboard API and its own traps: `dashboard/AGENTS.md`.
- **Live checks**: a scratch herdr tab with a real agent; prefer Deny / no-op choices on real boxes; verify the dashboard with GET only. The Pro's summon hotkey is not the default — `defaults read com.trungluong.AgentBar` first.

## Gotchas

### Talking to panes (parsers, sends)
1. **Wrapped screen vs exact match.** The feed shows the pane as drawn (wrapped/cut); `/api/answer` and `/api/permission` match the *unwrapped* text exactly, so every send does a pre-send pane read and echoes the pane's own text. The Swift parsers are ports of the dashboard's Python (`dashboard/server/lib/classify_pane.py`), pinned by fixtures generated from the real Python (`Tests/AgentBarTests/Fixtures/*-screens.json`): change the Python → regenerate fixtures and re-port.
2. **Swift and Python must join wrapped rows identically.** Herdr panes are 76 columns and Claude wraps box text with real newlines (the "unwrapped" read does not undo it). Plan title/path joining must match Python's `_join_wrapped_lines`, or sends are refused (`PanePermissionReader+Plan`, `PlanApprovalPythonParityTests`). Tool-box option rows longer than the pane are still cut on BOTH sides (Allow always can vanish) — fix both parsers together.
3. **Never resend a form batch; ticks toggle off.** A multi-question Submit is not atomic (`FormBatchDriver`); a resend would untick multi-select options. A step that reads the cursor on Submit/Next or a ticked option (`openPickerState` `.onExitRow`/`.hasTicks`) = someone is answering in the terminal: stop, never type.
4. **Plan box traps** (`PermissionCardModel+Plan`). Its "Yes…" rows are not allow rows (an "allow" would press row 1 = auto mode), so a plan card offers no allow/deny. Rows naming auto mode / auto-accept / bypass permissions need a second press. Feedback is submitted with Enter, never shift+tab: the box's own hint "shift+tab to approve with this feedback" APPROVES into auto mode.
5. **Uncertain = never resend.** A timeout, "NOT SUBMITTED" or "mid-sequence" reply means the text may already be typed; a second send types it twice (`textMayBeInInputBoxWords`). Headless sends (Jev, Tab-tag, Clear) auto-retry only a `.failed` reply (`AgentPanelModel.sendDirectMessage`); the card never auto-retries.
6. **The pre-send guard asks "is ANY picker open"** (`PaneQuestionReader.identity`), not "is one answerable": typed text into an open picker/box answers or denies it.
7. **Typed text is control-free** (`TerminalSafeText`): an ESC / Ctrl-C inside pasted text would be a keystroke in the agent's terminal.
8. **Slash rules must match the dashboard exactly.** `MessageDraftValidator` allows `/compact` (bare or with text) and `/clear` bare only, mirroring the dashboard's `is_allowed_slash_command`; inbox rows refuse every slash; OpenCode/Codex rows also refuse a leading `!` (shell in both tools). `CompactDraft` must match the web `ui/src/compactJob.ts` `parseCompactDraft` (shared table `CompactDraftTests`). Change both sides together.

### Compact
9. **Every compact is the dashboard's compact job, never a typed `/compact`** (owner decision): Message card, Tab-tag, Jev, Peek, ⋯ Compact and Park (`RowButtons.takesCompactJob`; Park's compact is its last step). The job swaps models through Claude's `/model` picker, where a stray key saves a global default (see `dashboard/AGENTS.md`).
10. **Never re-post a compact start.** A timed-out start is looked up by row; a job created at/after the press minus 5s clock skew is this press's even if finished (`CompactProgress`), else a second press sends the follow-up twice. A 409 `compact-running` is final (no retries). Answer/Review stay usable during the job except while `inPicker` is true.
11. **Gates differ on purpose.** Compact needs a Claude pane route only (the dashboard drives remote panes over ssh); Clear still needs `hasHookData` (`RowButtons.takesQuickCommands`). Contract: `.claude/compact-api-contract.md` in the main checkout (gitignored).

### Dashboard coupling
12. **The dashboard holds a hook prompt only while AgentBar is connected.** Every request carries `X-AgentBar: 1`: build requests through `DashboardEndpoint.agentBarRequest`, never a bare `URLRequest`, or prompts silently go to Claude only (10s unseen) and pending ones are released (15s).
13. **Never POST to the real dashboard in tests** (4711 and 4712 are live and type into real panes): use a fake on another port.
14. Card error "unknown command: herdr" = the dashboard process is stale, not AgentBar: restart it after pulling dashboard changes.
15. **Feed decoding is per entry** (`unreadableFeedNames`): one odd key (e.g. `machinesConfigError: null`) must not fail the whole state, or the panel shows a false "status feed down".
16. **Dashboard rows flap** between parsed picker / hook preview / plain blocked; `BlockerMemory` (45s) keeps Answer/Review steady. Detection lag is up to ~15s (screen sweep).
17. **Hook-request cards never read or type into the pane** (empty `paneId`, even when the row has one): the answer goes only to `/api/hook/permission/<id>/answer`; a 404 always shows `goneMessage`.
18. **Persona start: a live main session always wins**, including one waiting on the user — the dashboard's start endpoint has no "main is live" guard, so reading it as absent opens a duplicate session (`PersonaDeliveryEffect`). Starts are never auto-retried; an unreachable machine needs one more Return (owner ruling).
19. **Jev routing is duplicated server-side**: `dashboard/tests/test_jev_route.py` reads `Routing/OpenRouterJevClient.swift` / `RoutingSettings.swift` and fails on drift — change both together.

### Remote machines and other Claude hosts
20. **Remote rows have no local disk.** A pane id `air-m1:…` / `oracle:…` has no transcript or plan file on this Mac: a local read sees "missing" or, worse, a same-named local file (`PlanFileReader`). Forms come from the dashboard (`GET /api/session/latest` `pendingQuestion`); remote plan files are deferred.
21. **Air agents have no permission hook** (removed from the Air's `~/.claude/settings.json`: through the tunnel it hit the Pro's :4712 and got 401 every 10s). Air prompts are seen only by the ~15s screen sweep (missed while the pane is scrolled away). Nothing re-installs the hook; install is manual.
22. **Peer inbox (status-only rows) silently drops images** and any non-string content — images go as a file path in the text, and only for rows on this Mac (`acceptsImages`). The session sees an inbox message as a PEER ("Another Claude session sent…"): it cannot approve permissions. Protocol is undocumented (`peerProtocol: 1`); the pid changes when Desktop resumes a session, so never cache it.
23. **Status-only CLI/Desktop rows**: AgentBar runs tmux/herdr itself (`ExecutableLocator`: GUI apps lack the shell PATH). Every `AgentSwitchCoordinator` built in a test must pass a fake `tmuxSwitcher` (the default is real); never run real tmux/herdr or `open` a `claude://` URL in tests. Herdr does not see a pane running `tmux attach` as an agent, so there is no duplicate row.
24. **Claude Desktop jump needs Accessibility**; without it (or on an ambiguous match) it falls back to the `claude://` link. Wrong window? `open "agentbar://debug/claude-ax"` writes `~/Library/Logs/AgentBar/claude-ax.txt`.
25. Transcripts reach 130MB: tail-read only (`SessionTranscriptReader`).

### Windows, focus, keyboard (AppKit)
26. **Dictation needs AgentBar frontmost.** Dictation tools type into the frontmost app, and AgentBar is an accessory app with a non-activating panel. It activates only when a card text box appears or the search box is clicked (`TextInputActivation`); the plain ⌥Tab list must stay non-activating (activating mid-cycle steals focus from the app being left). Opt-out: `defaults write com.trungluong.AgentBar activatesForTextInput -bool NO`.
27. **Only a VISIBLE box takes the keyboard** (`AnswerTextView.takeKeyboard`). Every window (panel, corner card, Focus) draws the same model, so hidden windows build copies of a card's text box; a hidden copy calling `makeKey` left no key window and typed keys went nowhere. Focus mode's hidden measuring copy (`fit.isMeasuring`) must not build live text boxes. Live bug not fully cured; trace: `defaults write com.trungluong.AgentBar keyboardDebugLog -bool YES`, relaunch, read `~/Library/Logs/AgentBar/keyboard.log`.
28. **The corner window is `becomesKeyOnlyIfNeeded`**: a click on a row never makes it key, so a card text box must make its own window key (`AnswerTextView.viewDidMoveToWindow`). Real-window tests (GUI session, run alone): `AGENTBAR_REAL_KEYS=1 swift test --filter AnswerOtherRealKeysTests`, `AGENTBAR_CROSS_APP=1 swift test --filter CrossAppKeyboardTests`.
29. **Focus mode owns Esc, ⌘←/⌘→, ⌘↩ in every state, even typing** (`FocusKey`): a focused Message box once ate Esc and the overlay looked frozen.
30. **`SearchFieldView.body` must keep `field` at ONE call site.** Putting it in two `if`/`else` branches makes SwiftUI rebuild it on Tab-tagging and the AppKit first responder is lost (caret shows, keys go nowhere); focus-request timing patches did not fix it.
31. **An open ⋯ menu closes on any re-render** (the ~1s status refresh): `RowMoreMenuView` is `Equatable` on what it displays and applied with `.equatable()` — feed it only via `Content`, never raw nodes.
32. SwiftUI has no API to open a `Menu` programmatically: Enter on the highlighted ⋯ cannot open it (mouse only), and a confirming Done/Close pane pops back out as a capsule so its second press survives the menu closing.
33. **Never put a hit-testing overlay over a control**: a `.overlay(Color)` tint once swallowed every click on the footer notice's ✕ (`FooterNoticeViewTests` sends real mouse events).
34. **Never a SwiftUI `Settings` scene**: even an empty one opens a blank window at launch and on ⌘, (`StraySettingsWindow` closes strays).
35. **Don't retry drag-to-reorder in Settings › Accounts**: `.onMove` and `.draggable` both failed live in the grouped `Form`; ↑/↓ buttons only.
36. Small orange TEXT uses `WarningTextColor` (system orange is ~2.2:1 on light); orange is fine as a fill or dot.

### Build, resources, runtime
37. **The resource bundle is `FastTabPackage_AgentBar.bundle`, NOT `AgentBar_AgentBar`**: `build-agentbar-app.sh` copies it and fails if missing; locate it with `MermaidRenderer.scriptURL()`, never `Bundle.module` (traps). Rebuild `Markdown/Resources/pele.min.js` in `~/01_Project/diagram-kit`: entry `export { render, detectType, PeleError } from "pele"` → `esbuild --bundle --format=iife --global-name=Pele --minify --target=safari16`.
38. **Crash log**: uncaught exceptions land in `~/Library/Logs/AgentBar/crash-<yyyyMMdd-HHmmss>.log` (`log show` hides them as `<private>`). Look there first after any death. Test: `defaults write com.trungluong.AgentBar AgentBarTestCrash -bool YES` + relaunch.
39. **Keep-alive (Pro)**: launchd `com.trungluong.agentbar-keepalive` runs `scripts/agentbar-keepalive.sh` every 60s and relaunches AgentBar unless `~/Library/Application Support/AgentBar/clean-quit` exists (user quit) or `~/.local/state/app-lifecycle/AgentBar.deploying` is < 10 min old. That marker path is hard-coded in the script AND `CleanQuitMarker` — change both together. Install: `scripts/agentbar-keepalive.sh --install` (plist points at the main checkout's `dist/AgentBar.app`).
40. **Saved views store key `AgentBar.savedViews.v1`: never rename** (users' views vanish). The All page (`view: nil`) must stay byte-for-byte the plain list.
