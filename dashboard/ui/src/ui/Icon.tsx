import { indieTokens } from "@tektrg/design-tokens";
import "./Icon.css";
import {
  ArrowUpRight, Ban, Check, ChevronDown, ChevronLeft, ChevronRight, ChevronUp, Circle, CircleCheck,
  CircleDashed, CircleX, Clock, CornerDownLeft, Ellipsis, Inbox, Keyboard, List, LoaderCircle, MessageCircleQuestionMark, MessageSquare,
  Mic, OctagonAlert, Paperclip, Pin, Plus, Search, SendHorizontal, Settings, Sparkles, TriangleAlert, X,
  type LucideIcon,
} from "lucide-react";

/** The shared meaning map (skill indie-design, references/iconography.md):
 *  one concept, one glyph, in every app. Add a concept here, not a raw icon import. */
export const ICONS = {
  send: SendHorizontal,
  back: ChevronLeft,
  forward: ChevronRight,
  expand: ChevronDown,
  collapse: ChevronUp,
  close: X,
  more: Ellipsis,
  allow: Check,
  deny: Ban,
  done: CircleCheck,
  error: CircleX,
  warning: TriangleAlert,
  blocked: OctagonAlert,
  ask: MessageCircleQuestionMark,
  running: LoaderCircle,
  waiting: Clock,
  idle: Circle,
  loading: CircleDashed,
  settings: Settings,
  search: Search,
  add: Plus,
  open: ArrowUpRight,
  attach: Paperclip,
  mic: Mic,
  pin: Pin,
  newline: CornerDownLeft,
  inbox: Inbox,
  list: List,
  feedback: MessageSquare,
  typing: Keyboard,
  suggested: Sparkles,
} satisfies Record<string, LucideIcon>;

export type IconName = keyof typeof ICONS;
export type IconSize = keyof typeof indieTokens.icon.size;

type Props = {
  name: IconName;
  /** Token size: xs 12, sm 14, md 16 (default), lg 20, xl 24. */
  size?: IconSize;
  /** Bold stroke for 12-14px icons and active states. */
  bold?: boolean;
  /** Icon-only control? Name it on the button (aria-label), not here. A label here
   *  makes the icon itself announced (rare: a status icon with no text next to it). */
  label?: string;
  /** Status color (status icons only): need, ask, run, warn, park. Default: currentColor. */
  tone?: "need" | "ask" | "run" | "warn" | "park";
  className?: string;
};

/** Lucide icon with token size + stroke, colored by currentColor. Decorative by
 *  default (aria-hidden); the text next to it or the button's aria-label names it. */
export function Icon({ name, size = "md", bold, label, tone, className }: Props) {
  const Glyph = ICONS[name];
  const s = indieTokens.icon.size[size];
  const stroke = bold || s <= indieTokens.icon.size.sm ? indieTokens.icon.stroke.bold : indieTokens.icon.stroke.regular;
  return (
    <Glyph
      size={s}
      strokeWidth={stroke}
      absoluteStrokeWidth={false}
      className={["ui-icon", tone && `ui-icon--${tone}`, className].filter(Boolean).join(" ")}
      aria-hidden={label ? undefined : true}
      aria-label={label}
      role={label ? "img" : undefined}
      focusable="false"
    />
  );
}
