import { Icon, type IconName } from "../../ui/Icon";
import { useKeyboardOpen } from "../../hooks/useKeyboardOpen";
import type { PhoneTab } from "./phoneModel";

const ICONS: Record<PhoneTab, IconName> = { inbox: "inbox", agents: "list", feedback: "feedback", settings: "settings" };

const LABEL: Record<PhoneTab, string> = { inbox: "Inbox", agents: "Agents", feedback: "Feedback", settings: "Settings" };
const ORDER: PhoneTab[] = ["inbox", "agents", "feedback", "settings"];

/** Bottom navigation: four tabs, safe-area padded, 44pt+ targets. The Inbox
 *  badge is the number of agents waiting on you; the Feedback badge is new
 *  customer feedback you have not looked at yet. */
export function TabBar({ tab, onTab, inboxBadge, feedbackBadge = 0 }: { tab: PhoneTab; onTab: (t: PhoneTab) => void; inboxBadge: number; feedbackBadge?: number }) {
  const badge: Partial<Record<PhoneTab, number>> = { inbox: inboxBadge, feedback: feedbackBadge };
  const ariaLabel = (t: PhoneTab) => {
    const n = badge[t] ?? 0;
    if (n <= 0) return LABEL[t];
    return t === "inbox" ? `Inbox, ${n} waiting on you` : `Feedback, ${n} new`;
  };
  const keyboardOpen = useKeyboardOpen();
  return (
    <nav className="phone-tabbar indie-edge-fade-bottom" aria-label="Main" data-keyboard={keyboardOpen || undefined}>
      {ORDER.map((t) => (
        <button
          key={t}
          type="button"
          className="phone-tabbar__item"
          aria-current={t === tab ? "page" : undefined}
          aria-label={ariaLabel(t)}
          onClick={() => onTab(t)}
        >
          <Icon name={ICONS[t]} size="xl" bold={t === tab} />
          <span aria-hidden="true">{LABEL[t]}</span>
          {(badge[t] ?? 0) > 0 && <span className="phone-tabbar__badge" aria-hidden="true">{badge[t]}</span>}
        </button>
      ))}
    </nav>
  );
}
