import type { BoardRow } from "../types";
import { ReviewCard } from "./ReviewCard";
import { PlanCard } from "./PlanCard";
import { LatestMessage } from "./LatestMessage";
import { AskCard } from "./AskCard";
import { useNeedsYouEntry } from "../NeedsYouContext";

/** Phase 2b: the Review (permission Allow/Allow always/Deny), plan-mode
 *  approval, and latest-message + form-card views, composed by row state —
 *  mounted in the desktop `RowPanel` here, and in the phone row sheet by
 *  the mobile-layout phase. One row is exactly one of: blocked on a plain
 *  tool permission box (`ReviewCard`), blocked on a plan-approval box
 *  (`PlanCard`), or neither (`LatestMessage`, which itself renders the
 *  pending-question form card when the transcript has one). Ended rows
 *  (no live pane) get nothing — same rule `RowPanel.paneIdOf` already
 *  applies to the pane screen — unless the row waits on the owner: then its
 *  needs-you entry's question (`AskCard`), also when no transcript form shows. */
/** True when the row shows a Review / Plan card instead of LatestMessage. */
export function showsPermissionCard(row: BoardRow): boolean {
  return row.status !== "ended" && !!row.derived?.screenPermission && !!row.derived?.paneId;
}

export function RowDetailExtras({
  row,
  onToast,
  phone,
}: {
  row: BoardRow;
  onToast: (msg: string, ok: boolean) => void;
  phone?: boolean;
}) {
  // The row's needs-you entry (server-built): what it waits on. An asleep
  // Desktop session's board row is ended but still has its question.
  const entry = useNeedsYouEntry(row);
  const ask = entry ? <AskCard entry={entry} onToast={onToast} phone={phone} /> : null;
  if (row.status === "ended") return ask;
  const paneId = row.derived?.paneId ?? null;
  const permission = row.derived?.screenPermission ?? null;

  if (permission && paneId) {
    if (permission.kind === "plan") {
      return (
        <PlanCard rowId={row.rowId} paneId={paneId} permission={permission} onToast={onToast} phone={phone} />
      );
    }
    return <ReviewCard paneId={paneId} permission={permission} onToast={onToast} phone={phone} />;
  }

  return (
    <LatestMessage
      rowId={row.rowId}
      paneId={paneId}
      screenQuestion={row.derived?.screenQuestion}
      askFallback={ask}
      onToast={onToast}
      phone={phone}
    />
  );
}
