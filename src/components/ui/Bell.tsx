"use client";

import { Icon } from "./Icon";

/**
 * The shell's bell button (T7-D): a 44px icon button with a small count on it (none: no count). `place` "side" is the copy at the
 * head of the side menu, shown from 1024px only (the phone bar holds the other one), so one bell is visible at a time.
 */
export function BellButton({ label, count, onClick, onWarm, place = "bar" }: {
  label: string;
  count: number;
  onClick: () => void;
  onWarm?: () => void;
  place?: "bar" | "side";
}) {
  return (
    <button
      type="button"
      className={place === "side" ? "mz-bell mz-bell--side" : "mz-bell"}
      aria-label={label}
      aria-haspopup="dialog"
      data-testid="alerts-bell"
      onClick={onClick}
      onPointerEnter={onWarm}
      onFocus={onWarm}
    >
      <Icon name="bell" />
      {count > 0 ? <span className="mz-bell__count" data-testid="alerts-count" aria-hidden="true">{count}</span> : null}
    </button>
  );
}
