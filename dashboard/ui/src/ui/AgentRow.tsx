import { StatusBadge } from "./StatusBadge";
import { STATUS_META, type UiStatus } from "./status";
import { Icon } from "./Icon";
import "./AgentRow.css";

export interface AgentRowProps {
  initials: string;
  name: string;
  /** One line: latest activity / the question. Truncated with an ellipsis. */
  subtitle: string;
  /** Pre-formatted age, e.g. "2m". */
  age: string;
  status: UiStatus;
  /** Tints the leading edge for rows that need the user. */
  needsYou?: boolean;
  /** Shows the pin glyph before the name (pinned to the top of the home screen). */
  pinned?: boolean;
  /** Dims the row (ended / sleeping / a pinned session that is not running). */
  dim?: boolean;
  onPress?: () => void;
}

export function AgentRow({ initials, name, subtitle, age, status, needsYou, pinned, dim: dimProp, onPress }: AgentRowProps) {
  const dim = dimProp ?? (status === "sleep" || status === "end");
  return (
    <button
      type="button"
      className="ui-row"
      data-needs-you={needsYou || undefined}
      data-dim={dim || undefined}
      style={{ "--c": `var(${STATUS_META[status].colorVar})` } as React.CSSProperties}
      onClick={onPress}
    >
      <span className="ui-row__avatar" aria-hidden="true">
        {initials}
        <span className="ui-row__dot" />
      </span>
      <span className="ui-row__main">
        <span className="ui-row__name">
          {pinned && <Icon name="pin" size="xs" label="Pinned" className="ui-row__pin" />}
          {name}
        </span>
        <span className="ui-row__sub">{subtitle}</span>
      </span>
      <span className="ui-row__meta">
        <span className="ui-row__age">{age}</span>
        <StatusBadge status={status} />
      </span>
    </button>
  );
}
