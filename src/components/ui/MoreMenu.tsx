"use client";

import { useEffect, useId, useRef, useState } from "react";
import type { ReactNode } from "react";
import { Icon } from "./Icon";
import type { IconName } from "./Icon";

export type MoreMenuItem = { key: string; label: string; icon?: IconName; /** a destructive one: red, after a line */ danger?: boolean; onSelect: () => void };

/** Under the button, or over it when the window ends below; its end at the button's end, so it opens towards the page, and never past the window's edge. */
function place(button: HTMLElement, list: HTMLElement) {
  const at = button.getBoundingClientRect();
  const over = at.bottom + 4 + list.offsetHeight > window.innerHeight && at.top > window.innerHeight - at.bottom;
  const rtl = getComputedStyle(button).direction === "rtl";
  const width = list.offsetWidth, room = document.documentElement.clientWidth - width - 8;
  Object.assign(list.style, {
    top: over ? "auto" : `${at.bottom + 4}px`, bottom: over ? `${window.innerHeight - at.top + 4}px` : "auto",
    left: `${Math.max(8, Math.min(rtl ? at.left : at.right - width, room))}px`, right: "auto",
  });
}

/**
 * The rest of a row's actions behind one button, when the row leads with its main one. A list of buttons in the browser's own popover: it is
 * drawn over everything (a table that scrolls does not cut it), a press outside or Escape closes it, and Tab goes from the button into it.
 * `label` names the row («المزيد: بقالة الأمل»).
 */
export function MoreMenu({ label, items, disabled, children }: { /** the row's main action, kept on one line with the menu */ children?: ReactNode; label: string; items: MoreMenuItem[]; disabled?: boolean }) {
  const id = useId();
  const button = useRef<HTMLButtonElement>(null);
  const list = useRef<HTMLUListElement>(null);
  const [open, setOpen] = useState(false);
  useEffect(() => {
    if (!open) return;
    // it stands where the button was: it does not follow the page
    const hide = () => list.current?.hidePopover();
    window.addEventListener("scroll", hide, true);
    window.addEventListener("resize", hide);
    return () => { window.removeEventListener("scroll", hide, true); window.removeEventListener("resize", hide); };
  }, [open]);
  return (
    <span className="mz-more__pair">
      {children}
      <button ref={button} type="button" className="mz-btn mz-btn--ghost mz-more__btn" popoverTarget={id} aria-label={label} title={label} disabled={disabled}>
        <Icon name="more" />
      </button>
      <ul ref={list} id={id} popover="auto" className="mz-more" onToggle={(e) => {
        const now = e.newState === "open";
        setOpen(now);
        if (now && button.current && list.current) place(button.current, list.current);
      }}>
        {items.map((x) => (
          <li key={x.key}>
            <button type="button" className={`mz-more__item${x.danger ? " mz-more__item--danger" : ""}`} onClick={() => { list.current?.hidePopover(); x.onSelect(); }}>
              {x.icon ? <Icon name={x.icon} size="sm" /> : null}
              {x.label}
            </button>
          </li>
        ))}
      </ul>
    </span>
  );
}
