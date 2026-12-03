"use client";

import { useEffect, useId, useRef } from "react";
import type { ReactNode } from "react";
import { nativeCloseAction } from "./dialog-model";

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
  dismissible = true,
}: {
  open: boolean;
  onClose: () => void;
  title: string;
  closeLabel: string;
  children: ReactNode;
  wide?: boolean;
  /** false while a request is in flight: the close button is disabled and Escape does nothing, so the person cannot walk away from an unfinished action. */
  dismissible?: boolean;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  const titleId = useId();
  const dismissibleRef = useRef(dismissible);
  const openRef = useRef(open);
  useEffect(() => {
    dismissibleRef.current = dismissible;
    openRef.current = open;
  });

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
      onClose={() => {
        // Chromium closes a modal dialog on the third Escape and the Android back gesture closes it too, even when `cancel` was
        // prevented: a dialog that must stay open is shown again and the parent is not told it closed (R2-2).
        if (openRef.current && nativeCloseAction(dismissibleRef.current) === "reopen") { ref.current?.showModal(); return; }
        onClose();
      }}
      onCancel={dismissible ? undefined : (e) => e.preventDefault()}
    >
      {open ? (
        <div className="mz-stack">
          <div className="mz-dialog__head">
            <h2 id={titleId} className="mz-h-feature">
              {title}
            </h2>
            <button type="button" className="mz-btn mz-btn--ghost" onClick={onClose} disabled={!dismissible}>
              {closeLabel}
            </button>
          </div>
          {children}
        </div>
      ) : null}
    </dialog>
  );
}
