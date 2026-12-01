"use client";

import { useEffect, useId, useRef } from "react";
import type { ReactNode } from "react";

/**
 * Modal dialog on the native <dialog> element: the browser traps focus, Escape closes it and focus returns to the
 * opener. Square sheet, no shadow other than the backdrop (design system). `open` is controlled by the parent.
 */
export function Dialog({
  open,
  onClose,
  title,
  closeLabel,
  children,
  wide,
}: {
  open: boolean;
  onClose: () => void;
  title: string;
  closeLabel: string;
  children: ReactNode;
  wide?: boolean;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  const titleId = useId();

  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    if (open && !el.open) el.showModal();
    if (!open && el.open) el.close();
  }, [open]);

  return (
    <dialog
      ref={ref}
      className={`mz-dialog${wide ? " mz-dialog--wide" : ""}`}
      aria-labelledby={titleId}
      onClose={onClose}
    >
      {open ? (
        <div className="mz-stack">
          <div className="mz-dialog__head">
            <h2 id={titleId} className="mz-h-feature">
              {title}
            </h2>
            <button type="button" className="mz-btn mz-btn--ghost" onClick={onClose}>
              {closeLabel}
            </button>
          </div>
          {children}
        </div>
      ) : null}
    </dialog>
  );
}
