import { useEffect, useState, type ReactNode } from "react";
import { Text } from "@mantine/core";
import type { PickerQuestion, SessionLatestResponse } from "../types";
import { fetchSessionLatest } from "../api";
import { Markdown } from "./Markdown";
import { Block } from "./Block";
import { FormCard } from "./FormCard";

/** Latest assistant message (`GET /api/session/latest`) plus, when the
 *  agent is sitting on an unanswered multi-question AskUserQuestion turn,
 *  the form card. Nothing renders until the fetch settles (no flash of an
 *  empty card); an `ok:false` reply shows its reason instead of nothing.
 *  `screenQuestion` is the board sweep's screen-parsed copy of whatever
 *  picker is CURRENTLY open (`row.derived.screenQuestion`) — passed straight
 *  through to `FormCard`, which needs it (not the transcript copy here) to
 *  post an answer the server's fresh re-read will accept. */
/** A message longer than this collapses on the phone (no nested scroll). */
export const LONG_MESSAGE_CHARS = 600;
export const LONG_MESSAGE_LINES = 10;
const isLong = (t: string) => t.length > LONG_MESSAGE_CHARS || t.split("\n").length > LONG_MESSAGE_LINES;

export function LatestMessage({
  rowId,
  paneId,
  screenQuestion,
  onToast,
  phone,
  messageOnly,
  quietWhenUnavailable,
  askFallback,
}: {
  rowId: string;
  paneId: string | null;
  screenQuestion?: PickerQuestion | null;
  onToast: (msg: string, ok: boolean) => void;
  phone?: boolean;
  /** Skip the pending-question form (a permission/plan card is shown instead). */
  messageOnly?: boolean;
  /** Render nothing (not the reason) when there is no transcript to read —
   *  for context above a prompt card, where a reason would only be noise. */
  quietWhenUnavailable?: boolean;
  /** The row's needs-you question (`AskCard`): shown whenever the transcript
   *  form is not (no pane to answer into, no form in the transcript, no
   *  transcript at all), so a waiting row never shows only its last message. */
  askFallback?: ReactNode;
}) {
  const [latest, setLatest] = useState<SessionLatestResponse | null>(null);
  const [expanded, setExpanded] = useState(false);

  useEffect(() => {
    let dead = false;
    fetchSessionLatest(rowId).then((r) => {
      if (!dead) setLatest(r);
    });
    return () => {
      dead = true;
    };
    setExpanded(false);
  }, [rowId]);

  // Still loading: a pane row may yet get the transcript form, anything else never.
  if (latest === null) return paneId && !messageOnly ? null : <>{askFallback}</>;

  if (!latest.ok) {
    if (quietWhenUnavailable) return <>{askFallback}</>;
    return (
      <>
        <Block phone={phone} className="latest-message">
          <Text size="xs" c="dimmed">
            {latest.error || "no transcript to show"}
          </Text>
        </Block>
        {askFallback}
      </>
    );
  }
  const showForm = !messageOnly && !!latest.pendingQuestion && !!paneId;

  return (
    <>
      {latest.latestMessage && (
        <Block phone={phone} className="latest-message">
          <Text size="xs" c="dimmed" mb={4}>
            latest message
          </Text>
          {phone && isLong(latest.latestMessage) ? (
            <>
              <div className={expanded ? undefined : "latest-message__clamp"}>
                <Markdown text={latest.latestMessage} />
              </div>
              <button type="button" className="latest-message__toggle" aria-expanded={expanded} onClick={() => setExpanded((v) => !v)}>
                {expanded ? "Show less" : "Show more"}
              </button>
            </>
          ) : (
            <Markdown text={latest.latestMessage} />
          )}
        </Block>
      )}
      {!showForm && askFallback}
      {showForm && paneId && latest.pendingQuestion && (
        <FormCard
          paneId={paneId}
          form={latest.pendingQuestion}
          screenQuestion={screenQuestion}
          onToast={onToast}
          phone={phone}
        />
      )}
    </>
  );
}
