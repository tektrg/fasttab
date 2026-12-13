import { useRef, useState } from "react";
import { Button, Group, Text, Textarea } from "@mantine/core";
import type { NeedsYouRow } from "../types";
import { LOGGED_OUT_ERROR } from "../api";
import { Icon } from "../ui/Icon";
import { Block } from "./Block";
import "./DraftCard.css";

/** Chip on a Needs you row whose pane holds typed but unsent text. */
export function TypingChip() {
  return (
    <span className="draft-typing-chip">
      <Icon name="typing" size="xs" />
      Typing
    </span>
  );
}

/** Chip on a Needs you row showing Claude's suggested next message. */
export function SuggestedChip() {
  return (
    <span className="draft-suggested-chip" aria-label="Suggested by Claude">
      <Icon name="suggested" size="xs" />
      Suggested
    </span>
  );
}

export type DraftMode = "submit" | "replace";

export interface DraftReply {
  ok: boolean;
  state?: string;
  reason?: string;
  error?: string;
  code?: string;
}

/** POST /api/session/draft. `draft` is the text exactly as the server sent it:
 *  the server refuses ("draft-changed") when the pane no longer holds it. */
export async function postSessionDraft(body: {
  rowId: string;
  mode: DraftMode;
  draft: string;
  text?: string;
  /** Claude's suggestion, not the owner's typed text (Send suggestion / Edit & send). */
  suggested?: boolean;
}): Promise<DraftReply> {
  try {
    const r = await fetch("/api/session/draft", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        rowId: body.rowId,
        actor: "po",
        mode: body.mode,
        draft: body.draft,
        ...(body.mode === "replace" ? { text: body.text } : {}),
        ...(body.suggested ? { suggested: true } : {}),
      }),
    });
    if (r.status === 401) return { ok: false, error: LOGGED_OUT_ERROR };
    const parsed = (await r.json()) as DraftReply;
    return { ...parsed, ok: r.ok && parsed.ok === true };
  } catch (e) {
    return { ok: false, error: String(e) };
  }
}

const CHANGED_CODES = new Set(["draft-changed", "no-draft"]);

/** Wording per kind: the owner's typed draft, or Claude's suggestion. */
const WORDS = {
  typed: {
    caption: "Unsent draft in the terminal",
    submit: "Submit draft",
    replace: "Replace & send",
    submitted: "draft sent",
    replaced: "replaced and sent",
    changed: "the draft changed in the terminal",
  },
  suggested: {
    caption: "Suggested by Claude",
    submit: "Send suggestion",
    replace: "Edit & send",
    submitted: "suggestion sent",
    replaced: "edited and sent",
    changed: "the suggestion changed in the terminal",
  },
};

/** Row detail for reason "typing": the unsent draft, editable, with
 *  Submit draft (send what is in the pane) or Replace & send (clear the
 *  pane's box, type this text, send). Reason "suggested" (`draft.suggested`):
 *  Claude's suggestion, with Send suggestion / Edit & send. One request at a
 *  time; never retried. */
export function DraftCard({
  entry,
  onToast,
  phone,
}: {
  entry: NeedsYouRow;
  onToast: (msg: string, ok: boolean) => void;
  phone?: boolean;
}) {
  const draft = entry.draft!;
  const suggested = !!draft.suggested;
  const words = suggested ? WORDS.suggested : WORDS.typed;
  const [text, setText] = useState(draft.text);
  const [busy, setBusy] = useState(false);
  const inFlight = useRef(false);
  const [result, setResult] = useState<{ ok: boolean; msg: string } | null>(null);

  async function send(mode: DraftMode) {
    if (inFlight.current || !entry.rowId) return;
    inFlight.current = true;
    setBusy(true);
    setResult(null);
    const res = await postSessionDraft({ rowId: entry.rowId, mode, draft: draft.text, text, suggested });
    inFlight.current = false;
    setBusy(false);
    if (res.ok) {
      setResult({ ok: true, msg: "Sent." });
      onToast(mode === "replace" ? words.replaced : words.submitted, true);
      return;
    }
    const err = res.error || res.code || "not sent";
    const changed = res.code && (CHANGED_CODES.has(res.code) || res.code === "suggestion-changed");
    const msg = changed ? `${err} — ${words.changed}; this card updates on the next refresh.` : err;
    setResult({ ok: false, msg });
    onToast("not sent: " + err, false);
  }

  return (
    <Block phone={phone} className="draft-card appr-card">
      <Group gap="xs" mb={4}>
        {suggested ? <SuggestedChip /> : <TypingChip />}
        <Text size="xs" c="dimmed">
          {words.caption}
        </Text>
      </Group>
      <Textarea
        className="draft-text"
        aria-label={suggested ? "Suggestion" : "Draft"}
        value={text}
        onChange={(e) => setText(e.currentTarget.value)}
        autosize
        minRows={2}
        maxRows={12}
        disabled={busy}
      />
      {draft.collapsed && (
        <Text size="xs" c="dimmed" mt={4}>
          Part of this draft is a collapsed paste in the terminal — Replace &amp; send will not include it.
        </Text>
      )}
      {draft.truncated && (
        <Text size="xs" c="dimmed" mt={4}>
          Shown cut to 4000 characters — Submit draft still sends the full draft in the pane.
        </Text>
      )}
      <Group gap="sm" mt="sm" className="ui-control-row">
        <Button disabled={busy} loading={busy} onClick={() => void send("submit")}>
          {words.submit}
        </Button>
        <Button variant="light" disabled={busy || !text.trim()} onClick={() => void send("replace")}>
          {words.replace}
        </Button>
      </Group>
      {result && (
        <Text size="xs" c={result.ok ? "dimmed" : "red"} mt="xs">
          {result.ok ? result.msg : `Not sent: ${result.msg}`}
        </Text>
      )}
    </Block>
  );
}
