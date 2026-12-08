import type { ButtonHTMLAttributes } from "react";
import "./glass.css";
import "./ActionButton.css";

export type ActionVariant = "primary" | "secondary" | "danger" | "ask";
export type ActionSize = "md" | "sm";

interface Props extends ButtonHTMLAttributes<HTMLButtonElement> {
  variant?: ActionVariant;
  /** md = 44 tall; sm = 36 tall drawn inside a 44 hit area. */
  size?: ActionSize;
}

/** Glass control (ui/glass.css): primary and ask are the prominent, tinted
 *  glass; secondary and danger are neutral glass. */
export function ActionButton({ variant = "secondary", size = "md", className, type = "button", ...rest }: Props) {
  return (
    <button
      type={type}
      className={["ui-btn", "ui-glass", className].filter(Boolean).join(" ")}
      data-glass={variant === "primary" || variant === "ask" ? "prominent" : undefined}
      data-variant={variant}
      data-size={size}
      {...rest}
    />
  );
}
