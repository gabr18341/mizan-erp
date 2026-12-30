"use client";

import { Icon } from "./Icon";

/**
 * The shell's bell button (T7-D): a 44px icon button with a small count on it (none: no count). The shell has two, one visible at a
 * time: in the phone bar, and in the desktop top bar (feat/topbar-context).
 */
export function BellButton({ label, count, onClick, onWarm }: {
  label: string;
  count: number;
  onClick: () => void;
  onWarm?: () => void;
}) {
  return (
    <button
      type="button"
      className="mz-bell"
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
