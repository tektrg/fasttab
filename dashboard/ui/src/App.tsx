import { useCallback, useEffect, useRef, useState } from "react";
import { Notification, TextInput, UnstyledButton } from "@mantine/core";
import { focusPane, useDashboardState, useToast } from "./api";
import { useQuestionAlerts, ensureNotiPerm } from "./alerts";
import { usePhoneLayout } from "./hooks/usePhoneLayout";
import { FeedStrip } from "./components/FeedStrip";
import { NeedsYou } from "./components/NeedsYou";
import { BoardSection } from "./components/BoardSection";
import { ChiefCheckinsCard } from "./components/ChiefCheckinsCard";
import { PhoneShell } from "./components/phone/PhoneShell";
import { groupInbox, sortNeedsYou } from "./components/phone/phoneModel";
import { FeedbackTab } from "./feedback/FeedbackTab";
import { useFeedbackUnread } from "./feedback/feedbackUnread";
import { initialTabFromUrl, useOpenTabRequests } from "./feedback/feedbackPush";
import { ToastProvider } from "./ui/Toast";
import { filterAgents, type SearchableAgent } from "./agentMatch";
import type { NeedsYouRow } from "./types";
import { Icon } from "./ui/Icon";
import { PinsProvider } from "./PinsContext";
import { NeedsYouProvider } from "./NeedsYouContext";
import { PinnedSection } from "./components/PinnedSection";

function needsYouSearchable(n: NeedsYouRow): SearchableAgent {
  return { name: n.label, machine: "local", status: n.detail, latestLine: n.detail };
}

export default function App() {
  const state = useDashboardState();
  const { toast, show } = useToast();
  const phone = usePhoneLayout();
  useQuestionAlerts(state?.computed.needsYou);
  const [query, setQuery] = useState("");
  const [desktopTab, setDesktopTab] = useState<"agents" | "feedback">(() => initialTabFromUrl(window.location.search) ?? "agents");
  // A tapped feedback notification opens the Feedback tab (service worker message).
  useOpenTabRequests(useCallback(() => setDesktopTab("feedback"), []));
  const searchRef = useRef<HTMLInputElement | null>(null);
  // Phone mounts its own counter in PhoneShell (it owns the phone tab state).
  const feedbackUnread = useFeedbackUnread(!phone && desktopTab === "feedback");

  // Desktop-only: "/" focuses the search field (unless already typing
  // somewhere else), Escape clears it — same shortcut convention as most
  // filterable lists.
  useEffect(() => {
    if (phone) return;
    const onKey = (e: KeyboardEvent) => {
      const target = e.target as HTMLElement | null;
      const typing = target && /^(input|textarea|select)$/i.test(target.tagName);
      if (e.key === "/" && !typing) {
        e.preventDefault();
        searchRef.current?.focus();
      } else if (e.key === "Escape" && target === searchRef.current) {
        setQuery("");
        searchRef.current?.blur();
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [phone]);

  const onFocus = useCallback(
    async (paneId: string, label: string) => {
      ensureNotiPerm();
      const res = await focusPane(paneId);
      show(
        res.ok ? "focused: " + (label || paneId) : "focus failed: " + (res.error || "?"),
        !!res.ok,
      );
    },
    [show],
  );

  const onToast = useCallback(
    (msg: string, ok: boolean) => show(msg, ok),
    [show],
  );

  if (!state) {
    return (
      <div>
        <header className="indie-edge-fade-top">
          <h1>CHIEF DASHBOARD</h1>
          <div className="meta" id="clock">
            connecting…
          </div>
        </header>
      </div>
    );
  }

  const c = state.computed;
  // The server files every entry (needs_you_sections.py): Needs you in its
  // order (feed notices included), Older questions collapsed, Parked left out.
  const shownNeeds = (rows: NeedsYouRow[]) =>
    filterAgents(rows.map((n) => ({ ...needsYouSearchable(n), _n: n })), query).map((x) => x._n as NeedsYouRow);
  const inboxGroups = groupInbox(c.needsYou);
  const inboxNow = shownNeeds(sortNeedsYou([...inboxGroups.feed, ...inboxGroups.needsYou]));
  const inboxOlder = shownNeeds(inboxGroups.older);
  const inboxSuggested = shownNeeds(inboxGroups.suggested);

  // Phone layout: a completely separate tree, not CSS-hidden desktop chrome
  // — the table/kanban/bulk-bar/column-menus/view-switcher are simply never
  // mounted below this width, rather than hidden and still paying their
  // render/poll cost.
  if (phone) {
    return (
      <div onClick={ensureNotiPerm}>
        <ToastProvider>
          <PinsProvider serverPins={state.pins}>
            <NeedsYouProvider entries={state.computed.needsYou}>
              <PhoneShell state={state} />
            </NeedsYouProvider>
          </PinsProvider>
        </ToastProvider>
      </div>
    );
  }

  return (
    <PinsProvider serverPins={state.pins}>
    <NeedsYouProvider entries={state.computed.needsYou}>
    <div onClick={ensureNotiPerm}>
      <header className="indie-edge-fade-top">
        <h1>CHIEF DASHBOARD</h1>
        <div className="meta" id="clock">
          {new Date(state.serverTimeTs * 1000).toLocaleTimeString()} · live
        </div>
      </header>

      <nav className="desktop-tabs" aria-label="Dashboard sections">
        {(["agents", "feedback"] as const).map((t) => (
          <button key={t} type="button" aria-current={desktopTab === t ? "page" : undefined} onClick={() => setDesktopTab(t)}>
            {t === "agents" ? "Agents" : "Feedback"}
            {t === "feedback" && feedbackUnread > 0 && (
              <span className="tab-new-dot" aria-label={`${feedbackUnread} new feedback`}>{feedbackUnread}</span>
            )}
          </button>
        ))}
      </nav>

      {desktopTab === "feedback" && <FeedbackTab layout="table" onToast={onToast} />}

      {desktopTab === "agents" && (<>
      <FeedStrip state={state} />

      <div className="desktop-search-bar">
        <TextInput
          ref={searchRef}
          value={query}
          onChange={(e) => setQuery(e.currentTarget.value)}
          placeholder="Filter agents by name, machine, folder, status, pane id… ( / to focus )"
          size="xs"
          rightSection={
            query ? (
              <UnstyledButton aria-label="clear filter" onClick={() => setQuery("")}>
                <Icon name="close" size="sm" />
              </UnstyledButton>
            ) : null
          }
        />
      </div>

      <ChiefCheckinsCard />

      <PinnedSection state={state} onFocus={onFocus} onToast={onToast} />

      <section>
        <h2>
          <span>NEEDS YOU</span>
          <span id="needsyou-count" className="small">
            {inboxNow.length}
          </span>
        </h2>
        <NeedsYou rows={inboxNow} onFocus={onFocus} onToast={onToast} />
        {inboxOlder.length > 0 && (
          <details data-section="older">
            <summary className="small">Older questions ({inboxOlder.length}) — waited over 3 days</summary>
            <NeedsYou rows={inboxOlder} onFocus={onFocus} onToast={onToast} />
          </details>
        )}
        {inboxSuggested.length > 0 && (
          <details data-section="suggested" open>
            <summary className="small">Suggested ({inboxSuggested.length}) — Claude's next-message ideas on idle panes</summary>
            <NeedsYou rows={inboxSuggested} onFocus={onFocus} onToast={onToast} />
          </details>
        )}
      </section>

      <section>
        <h2>
          <span>BOARD</span>
          <span id="board-count" className="small"></span>
        </h2>
        <BoardSection onToast={onToast} onFocus={onFocus} />
      </section>
      </>)}

      <footer>
        Editable only for custom board columns plus two existing buttons: row
        click focuses a pane, and a QUESTION row&apos;s Confirm sends one staged
        answer into that pane. Nothing here can push, tag, deploy, merge, or
        delete anything. Raw JSON:{" "}
        <a className="link" href="/api/state">
          /api/state
        </a>
      </footer>

      {toast && (
        <Notification
          id="toast"
          color={toast.ok ? "green" : "red"}
          title={toast.ok ? "Done" : "Action failed"}
          withCloseButton={false}
          style={{ position: "fixed", bottom: 16, right: 16, zIndex: 100, minWidth: 240 }}
        >
          {toast.msg}
        </Notification>
      )}
    </div>
    </NeedsYouProvider>
    </PinsProvider>
  );
}
