import type { ButtonHTMLAttributes } from "react";
import "./choice.css";

interface Props extends ButtonHTMLAttributes<HTMLButtonElement> {
  /** The agent's recommended choice: accent border. */
  recommended?: boolean;
}

/** A solid choice option (ui/choice.css) — never glass: options are read
 *  before they are picked. Actions (Allow, Send, Submit) use ActionButton. */
export function ChoiceButton({ recommended, className, type = "button", ...rest }: Props) {
  return (
    <button
      type={type}
      className={["ui-choice", className].filter(Boolean).join(" ")}
      data-recommended={recommended || undefined}
      {...rest}
    />
  );
}
