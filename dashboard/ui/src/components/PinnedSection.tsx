import { useMemo } from "react";
import { Button } from "@mantine/core";
import type { FullState } from "../types";
import { fmtAge } from "../api";
import { usePins } from "../PinsContext";
import { notRunningText, pinnedEntries } from "../pins";
import { buildAgents, needsYouSubtitle, needsYouUiStatus } from "./phone/phoneModel";
import { StatusBadge } from "../ui/StatusBadge";
import { Icon } from "../ui/Icon";

/** Desktop "PINNED" section above NEEDS YOU: the agents pinned from any device
 *  (card ⋯ menu here, the sheet menu on the phone). A row click focuses the
 *  pane; a pinned agent that needs you is answered in NEEDS YOU below. Hidden
 *  when nothing is pinned. */
export function PinnedSection({
  state,
  onFocus,
  onToast,
}: {
  state: FullState;
  onFocus: (paneId: string, label: string) => void;
  onToast: (msg: string, ok: boolean) => void;
}) {
  const pinsApi = usePins();
  const rows = state.board?.rows;
  const entries = useMemo(
    () =>
      pinnedEntries(
        pinsApi?.pins ?? [],
        buildAgents(rows ?? [], { excludeInbox: false }, state.computed.sleepingSessions ?? [], state.serverTimeTs),
        state.computed.needsYou,
      ),
    [pinsApi?.pins, rows, state.computed.sleepingSessions, state.computed.needsYou, state.serverTimeTs],
  );
  if (!pinsApi || entries.length === 0) return null;

  return (
    <section data-section="pinned">
      <h2>
        <span>PINNED</span>
        <span className="small">{entries.length}</span>
      </h2>
      <table className="ny-table pinned-table">
        <colgroup>
          <col style={{ width: "12%" }} />
          <col style={{ width: "20%" }} />
          <col style={{ width: "14%" }} />
          <col style={{ width: "8%" }} />
          <col />
          <col style={{ width: "88px" }} />
        </colgroup>
        <tbody>
          {entries.map(({ pin, agent, needs }) => {
            const paneId = agent && agent.bucket !== "ended" ? agent.row?.derived.paneId ?? null : null;
            const status = needs ? needsYouUiStatus(needs.kind, needs.reason) : agent ? agent.ui : "end";
            const detail = needs ? needsYouSubtitle(needs) : agent ? agent.subtitle : notRunningText(pin);
            const name = agent?.name ?? pin.name;
            return (
              <tr
                key={pin.key}
                data-pin={pin.key}
                className={"needsyou-row" + (agent ? "" : " pinned-row--gone")}
                title={paneId ? "focus this pane in herdr" : undefined}
                onClick={() => paneId && onFocus(paneId, name)}
              >
                <td><StatusBadge status={status} /></td>
                <td>
                  <Icon name="pin" size="xs" label="Pinned" className="pinned-row__pin" /> {name}
                </td>
                <td className="small">{[pin.machine !== "local" ? pin.machine : null, pin.project].filter(Boolean).join(" · ")}</td>
                <td className="small">{needs ? fmtAge(needs.sinceSec) : agent ? fmtAge(agent.ageSec) : ""}</td>
                <td className="wrap small">{detail}</td>
                <td onClick={(e) => e.stopPropagation()}>
                  <Button
                    variant="subtle"
                    size="compact-xs"
                    aria-label={`Unpin ${name}`}
                    onClick={() => void pinsApi.toggle(pin.key, pin.name).then((err) => err && onToast(err, false))}
                  >
                    Unpin
                  </Button>
                </td>
              </tr>
            );
          })}
        </tbody>
      </table>
    </section>
  );
}
