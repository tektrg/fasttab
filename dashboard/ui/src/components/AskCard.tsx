import { Badge, Group, Stack, Text } from "@mantine/core";
import type { AnswerMode, NeedsYouAsk, NeedsYouRow } from "../types";
import { Block } from "./Block";
import { MarkdownInline } from "./Markdown";
import { PanelessPrompt } from "./HookRequestCard";
import { PreviewBox, QuestionBox } from "./NeedsYou";
import { DraftCard } from "./DraftCard";

/** Where the owner answers, per the server's `answerMode` (needs_you_sections). */
export const ANSWER_PATH: Record<AnswerMode, string> = {
  "hook-card": "Answer it here, or in Claude on the Mac — whichever is first wins.",
  pane: "Answer it in its terminal pane.",
  "send-message": "Reply with a message — it wakes the session.",
  "open-in-claude": "Answer it in Claude on the Mac.",
  "open-app": "Answer it in Antigravity.",
  terminal: "Only its terminal can unstick it.",
  draft: "Send it from here, or press Enter in its terminal pane.",
};

const KIND_LABEL: Record<NeedsYouAsk["kind"], string> = {
  "feed-broken": "FEED BROKEN",
  "hook-question": "QUESTION",
  "hook-permission": "PERMISSION",
  picker: "QUESTION",
  preview: "QUESTION",
  permission: "PERMISSION",
  plan: "PLAN",
  "wrap-up": "ASKED",
  "transcript-question": "ASKED",
  login: "LOGIN",
  waiting: "WAITING",
  draft: "TYPING",
  suggestion: "SUGGESTED",
};

/** Older servers send no `ask`: build the same summary from the entry. */
function askOf(entry: NeedsYouRow): NeedsYouAsk {
  return (
    entry.ask ?? {
      kind: "waiting",
      title: "",
      text: entry.detail || entry.label,
      context: "",
      options: [],
      multi: false,
      more: 0,
      answerMode: entry.answerMode ?? null,
    }
  );
}

/** What a needs-you row waits on, in its detail. The interactive card when
 *  there is one (hook prompt, wrap-up actions, a pane picker), else the
 *  server's `ask` read-only with the way to answer it — never nothing. */
export function AskCard({
  entry,
  onToast,
  phone,
}: {
  entry: NeedsYouRow;
  onToast: (msg: string, ok: boolean) => void;
  phone?: boolean;
}) {
  if (entry.answerMode === "draft" && entry.draft && entry.rowId) return <DraftCard entry={entry} onToast={onToast} phone={phone} />;
  if (!entry.paneId || entry.hookRequest?.tool) {
    if (entry.hookRequest || entry.wrapUpQuestion || entry.transcriptQuestion) {
      const card = <PanelessPrompt row={entry} onToast={onToast} phone={phone} />;
      // A wrap-up question with no session id has no card: fall through.
      if (entry.hookRequest || entry.transcriptQuestion || entry.agentSession) return card;
    }
  } else if (entry.question) {
    const q = entry.question;
    return <QuestionBox key={entry.paneId + "::" + q.title + "::" + q.question} paneId={entry.paneId} q={q} onToast={onToast} />;
  } else if (entry.questionPreview) {
    return <PreviewBox p={entry.questionPreview} />;
  }
  return <AskSummary ask={askOf(entry)} phone={phone} />;
}

/** Read-only: badge, title, the question / prompt, its options, the answer path. */
export function AskSummary({ ask, phone }: { ask: NeedsYouAsk; phone?: boolean }) {
  const path = ask.answerMode ? ANSWER_PATH[ask.answerMode] : "";
  return (
    <Block phone={phone} className="ask-summary appr-card">
      <Group gap="xs" mb={4}>
        <Badge size="sm" variant="light" color="gray">
          {KIND_LABEL[ask.kind] ?? "WAITING"}
        </Badge>
        {ask.title ? (
          <Text size="xs" c="dimmed">
            {ask.title}
            {ask.more > 0 ? ` (+${ask.more} more)` : ""}
          </Text>
        ) : null}
      </Group>
      {ask.context ? (
        <Text size="xs" c="dimmed" mb="xs">
          <MarkdownInline text={ask.context} />
        </Text>
      ) : null}
      <Text mb="xs">
        <MarkdownInline text={ask.text} />
      </Text>
      {ask.options.length > 0 && (
        <Stack gap={2} mb="xs">
          {ask.options.map((o, i) => (
            <div key={i}>
              <Text size="sm">
                {i + 1}. {o.label}
              </Text>
              {o.description ? (
                <Text size="xs" c="dimmed">
                  <MarkdownInline text={o.description} />
                </Text>
              ) : null}
            </div>
          ))}
        </Stack>
      )}
      {path ? (
        <Text size="xs" c="dimmed">
          {path}
        </Text>
      ) : null}
    </Block>
  );
}
