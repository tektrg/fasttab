import type { NeedsYouRow } from "../../types";
import { fmtAge } from "../../api";
import { AgentRow } from "../../ui/AgentRow";
import { SwipeRow } from "../../ui/SwipeRow";
import { QuickAnswerBar } from "./QuickAnswerBar";
import { emptyInboxText, groupInbox, initialsOf, needsYouUiStatus, type PhoneAgent } from "./phoneModel";
import { notRunningText, type PinnedEntry } from "../../pins";

const needsKey = (n: NeedsYouRow) => (n.paneId ?? n.agentSession ?? n.label) + "::" + n.kind + "::" + (n.hookRequest?.requestId ?? "");

/** One waiting prompt: the row plus its one-tap answers (hook prompts). */
function NeedsYouItem({ n, pinned, onOpen }: { n: NeedsYouRow; pinned?: boolean; onOpen: (n: NeedsYouRow) => void }) {
  return (
    <AgentRow
      initials={initialsOf(n.label)}
      name={n.label}
      subtitle={n.machine && n.machine !== "local" ? `${n.machine} · ${n.detail}` : n.detail}
      age={fmtAge(n.sinceSec)}
      status={needsYouUiStatus(n.kind)}
      needsYou={n.kind !== "feed-broken"}
      pinned={pinned}
      onPress={n.kind === "feed-broken" ? undefined : () => onOpen(n)}
    />
  );
}

/** Inbox tab (the home screen): Pinned agents first, then agents waiting on
 *  you — Questions, then Blocked (then feed outage notices). A pinned agent
 *  that needs you answers from its pinned row and is not listed twice. Never
 *  blank: the empty state says how many agents work. */
export function InboxTab({
  needsYou,
  pinned = [],
  workingCount,
  onOpen,
  onOpenAgent,
  onUnpin,
  onGoAgents,
  onToast,
}: {
  needsYou: NeedsYouRow[];
  pinned?: PinnedEntry[];
  workingCount: number;
  onOpen: (n: NeedsYouRow) => void;
  onOpenAgent?: (a: PhoneAgent) => void;
  onUnpin?: (key: string, name: string) => void;
  onGoAgents: () => void;
  onToast: (msg: string, ok: boolean) => void;
}) {
  const shownPinned = new Set(pinned.map((e) => e.needs).filter(Boolean));
  const rest = needsYou.filter((n) => !shownPinned.has(n));
  const g = groupInbox(rest);
  const sections: [string, string, NeedsYouRow[]][] = [
    ["questions", "Questions", g.questions],
    ["blocked", "Blocked", g.blocked],
    ["feed", "Feed problems", g.feed],
  ];

  const pinnedRow = (e: PinnedEntry) => {
    const { pin, agent, needs } = e;
    let body;
    if (needs) {
      body = <NeedsYouItem n={needs} pinned onOpen={onOpen} />;
    } else if (agent) {
      body = (
        <AgentRow
          initials={initialsOf(agent.name)}
          name={agent.name}
          subtitle={agent.subtitle}
          age={fmtAge(agent.ageSec)}
          status={agent.ui}
          pinned
          onPress={() => onOpenAgent?.(agent)}
        />
      );
    } else {
      body = (
        <AgentRow
          initials={initialsOf(pin.name)}
          name={pin.name}
          subtitle={notRunningText(pin)}
          age=""
          status="end"
          pinned
          dim
          onPress={() => onToast("Not running. Swipe left to unpin.", true)}
        />
      );
    }
    return (
      <div key={pin.key} data-pin={pin.key}>
        <SwipeRow actions={[{ label: "Unpin", tone: "neutral", onPress: () => onUnpin?.(pin.key, pin.name) }]}>{body}</SwipeRow>
        {needs && <QuickAnswerBar key={needs.hookRequest?.requestId} request={needs.hookRequest} onToast={onToast} />}
      </div>
    );
  };

  const empty = rest.length === 0;
  return (
    <div className="phone-list">
      {pinned.length > 0 && (
        <section data-section="pinned">
          <div className="phone-section-head">
            <span>Pinned</span>
            <span className="phone-section-head__count">{pinned.length}</span>
          </div>
          <div className="phone-section-body">{pinned.map(pinnedRow)}</div>
        </section>
      )}
      {empty ? (
        <div className="phone-empty" data-testid="inbox-empty">
          <div>{emptyInboxText(workingCount)}</div>
          <button type="button" className="phone-link" onClick={onGoAgents}>
            See Agents
          </button>
        </div>
      ) : (
        sections
          .filter(([, , rows]) => rows.length > 0)
          .map(([id, title, rows]) => (
            <section key={id} data-section={id}>
              <div className="phone-section-head">
                <span>{title}</span>
                <span className="phone-section-head__count">{rows.length}</span>
              </div>
              <div className="phone-section-body">
                {rows.map((n) => (
                  <div key={needsKey(n)}>
                    <NeedsYouItem n={n} onOpen={onOpen} />
                    <QuickAnswerBar key={n.hookRequest?.requestId} request={n.hookRequest} onToast={onToast} />
                  </div>
                ))}
              </div>
            </section>
          ))
      )}
    </div>
  );
}
