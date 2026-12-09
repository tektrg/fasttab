import { useCallback, useMemo, useState } from "react";
import type { FullState, NeedsYouRow } from "../../types";
import { useToast } from "../../ui/Toast";
import { TabBar } from "./TabBar";
import { InboxTab } from "./InboxTab";
import { AgentsTab } from "./AgentsTab";
import { SettingsTab } from "./SettingsTab";
import { FeedbackTab } from "../../feedback/FeedbackTab";
import { useFeedbackUnread } from "../../feedback/feedbackUnread";
import { initialTabFromUrl, useOpenTabRequests } from "../../feedback/feedbackPush";
import { PhoneSheet } from "./PhoneSheet";
import { PromptSheet } from "./PromptSheet";
import { PersonaMessageSheet } from "./PersonaMessageSheet";
import { usePhoneBoard } from "./usePhoneBoard";
import {
  buildAgents,
  filterCounts,
  inboxBadgeCount,
  sortNeedsYou,
  type PhoneAgent,
  type PhoneTab,
} from "./phoneModel";
import { usePins } from "../../PinsContext";
import { pinnedEntries } from "../../pins";
import "./phone.css";

const TITLE: Record<PhoneTab, string> = { inbox: "Inbox", agents: "Agents", feedback: "Feedback", settings: "Settings" };

// One row per session: the key survives the prompt changing (question -> permission).
const promptKey = (n: NeedsYouRow) => n.agentSession ?? n.label;

/** The phone app: four tabs (Inbox / Agents / Feedback / Settings) over the same
 *  dashboard state and session board the desktop reads. A row pushes a full-screen
 *  detail screen (ui/Screen); the header "+" opens the persona message screen.
 *  Mounted by App.tsx instead of the desktop chrome below ~640px, inside a
 *  `ToastProvider` (toasts sit above the tab bar via --ui-tabbar-height). */
export function PhoneShell({ state }: { state: FullState }) {
  const ui = useToast();
  const onToast = useCallback((message: string, _ok: boolean) => void ui.show({ message }), [ui]);
  const onUndo = useCallback(
    (message: string, undo: () => void) => void ui.show({ message, actionLabel: "Undo", onAction: undo }),
    [ui],
  );

  const { board, reload } = usePhoneBoard();
  const [chromeSlot, setChromeSlot] = useState<HTMLDivElement | null>(null);
  const [tab, setTab] = useState<PhoneTab>(() => initialTabFromUrl(window.location.search) ?? "inbox");
  // A tapped feedback notification opens the Feedback tab (service worker message).
  useOpenTabRequests(useCallback(() => setTab("feedback"), []));
  const feedbackUnread = useFeedbackUnread(tab === "feedback");
  // `?agent=<rowId>`: a native push tap opens that agent (apns_fan_out.agent_path).
  const [openRowId, setOpenRowId] = useState<string | null>(() => new URLSearchParams(window.location.search).get("agent"));
  const [promptId, setPromptId] = useState<string | null>(null);
  const [personaOpen, setPersonaOpen] = useState(false);

  const rows = board?.rows ?? [];
  const needsYou = useMemo(() => sortNeedsYou(state.computed.needsYou), [state.computed.needsYou]);
  // Rows the Inbox shows (server section needsYou / olderQuestions) are left out.
  const agents = useMemo(
    () => buildAgents(rows, { excludeInbox: true }, state.computed.sleepingSessions ?? [], state.serverTimeTs),
    [rows, state.computed.sleepingSessions, state.serverTimeTs],
  );
  const workingCount = filterCounts(agents).working;
  // Pinned agents lead the home screen, including ones waiting on you
  // (built with no Inbox exclusion so their prompt rides on the pinned row).
  const pinsApi = usePins();
  const pinned = useMemo(
    () =>
      pinnedEntries(
        pinsApi?.pins ?? [],
        buildAgents(rows, { excludeInbox: false }, state.computed.sleepingSessions ?? [], state.serverTimeTs),
        needsYou,
      ),
    [pinsApi?.pins, rows, needsYou, state.computed.sleepingSessions, state.serverTimeTs],
  );
  const togglePin = useCallback(
    (key: string, name: string) => {
      void pinsApi?.toggle(key, name).then((err) => err && onToast(err, false));
    },
    [pinsApi, onToast],
  );

  const openNeedsYou = (n: NeedsYouRow) => {
    // OpenCode / Codex prompts sit on a pane but carry their own request:
    // only the prompt sheet can answer them (PanelessPrompt).
    if (!n.paneId || n.hookRequest?.tool) {
      setPromptId(promptKey(n));
      return;
    }
    const row = rows.find((r) => r.derived.paneId === n.paneId);
    if (row) setOpenRowId(row.rowId);
    else onToast("still loading detail for this agent — try again in a moment", false);
  };

  const openAgent = (a: PhoneAgent) => {
    if (a.row) setOpenRowId(a.row.rowId);
    else onToast("Asleep — open it in Claude on the Mac", true);
  };

  const openRow = rows.find((r) => r.rowId === openRowId) ?? null;
  const promptRow = needsYou.find((n) => promptKey(n) === promptId) ?? null;

  return (
    <div className="phone-app">
      {/* Edge fade ("the fade IS the bar"): the header is pinned at the screen's
          top edge with no color of its own; the gradient runs from that edge under
          its controls (and the Agents search + chips, portalled into the slot). */}
      <header className="indie-edge-fade-top">
        <h1>{TITLE[tab]}</h1>
        {tab !== "settings" && (
          <button
            type="button"
            aria-label="message a persona"
            title="Message a persona (or start one)"
            className="phone-new-session"
            onClick={() => setPersonaOpen(true)}
          >
            +
          </button>
        )}
        <div className="phone-header-slot" ref={setChromeSlot} />
      </header>

      {tab === "inbox" && (
        <InboxTab
          needsYou={needsYou}
          pinned={pinned}
          workingCount={workingCount}
          onOpen={openNeedsYou}
          onOpenAgent={openAgent}
          onUnpin={togglePin}
          onGoAgents={() => setTab("agents")}
          onToast={onToast}
        />
      )}
      {tab === "agents" && <AgentsTab chromeSlot={chromeSlot} agents={agents} onOpen={openAgent} onToast={onToast} onUndo={onUndo} onRefetch={reload} isPinned={pinsApi?.isPinned} onTogglePin={pinsApi ? togglePin : undefined} />}
      {tab === "feedback" && <FeedbackTab layout="cards" onToast={onToast} />}
      {tab === "settings" && <SettingsTab state={state} />}

      <TabBar tab={tab} onTab={setTab} inboxBadge={inboxBadgeCount(needsYou)} feedbackBadge={feedbackUnread} />

      <PhoneSheet
        row={openRow}
        properties={board?.properties ?? []}
        onClose={() => setOpenRowId(null)}
        onToast={onToast}
        onUndo={onUndo}
        onRefetch={reload}
      />
      <PromptSheet row={promptRow} onClose={() => setPromptId(null)} onToast={onToast} />
      <PersonaMessageSheet opened={personaOpen} rows={rows} onClose={() => setPersonaOpen(false)} onToast={onToast} />
    </div>
  );
}
