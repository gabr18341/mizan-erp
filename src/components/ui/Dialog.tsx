"use client";

import { useEffect, useId, useLayoutEffect, useRef, useState, useSyncExternalStore } from "react";
import type { ReactNode } from "react";
import { nativeCloseAction } from "./dialog-model";
import { Banner } from "./Banner";
import { cover, serverSnapshot, snapshot, subscribe, under } from "./notify-store";
import { InDialog } from "./Raised";
import { Icon } from "./Icon";
import type { IconName } from "./Icon";

/** What a dialog is about, shown by its colour and icon: a question to confirm, a warning, a destructive act, a success or a note. */
export type DialogTone = "confirm" | "warning" | "danger" | "success" | "info";
const TONE_ICON: Record<DialogTone, IconName> = { confirm: "question", warning: "alert", danger: "octagon", success: "checkCircle", info: "info" };

/** A refusal raised by the page under this dialog, or straight from an answer: the dialog says it, for the page cannot be read. */
function SaidUnder({ dialog }: { dialog: symbol }) {
  const state = useSyncExternalStore(subscribe, snapshot, serverSnapshot);
  return under(state, dialog).map((n) => <Banner key={n.id} noPrint tone="error" action={n.action}><span data-testid={n.testId}>{n.text}</span></Banner>);
}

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
  tone,
  description,
  closeButton = true,
}: {
  open: boolean;
  onClose: () => void;
  title: string;
  closeLabel: string;
  children: ReactNode;
  wide?: boolean;
  /** false while a request is in flight: the close button is disabled and Escape does nothing, so the person cannot walk away from an unfinished action. */
  dismissible?: boolean;
  /** Colours the sheet's top edge and puts the tone's icon beside the title. The role stays "dialog" (screens and tests find dialogs by it); `description` is read with the title. */
  tone?: DialogTone;
  /** One line under the title (what will happen); read with the title when the dialog opens. */
  description?: string;
  /**
   * false: no close button in the header, for a form whose own footer has the way back (the till's dialogs: one «إلغاء», and the
   * dialog's first field, not «إلغاء», takes the focus when it opens). Escape still closes it when dismissible.
   */
  closeButton?: boolean;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  const titleId = useId();
  const descId = useId();
  const dismissibleRef = useRef(dismissible);
  const openRef = useRef(open);
  useEffect(() => {
    dismissibleRef.current = dismissible;
    openRef.current = open;
  });

  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    if (open && !el.open) {
      el.showModal();
      // the field the dialog is for takes the focus (data-autofocus), not the first button of the sheet
      el.querySelector<HTMLElement>("[data-autofocus]")?.focus();
    }
    if (!open && el.open) el.close();
  }, [open]);

  // the notes behind it wait until it closes (they could be neither read nor closed)
  const [mine] = useState(() => Symbol());
  useLayoutEffect(() => (open ? cover(mine) : undefined), [open, mine]);

  // Next keeps a visited page alive but hidden (cacheComponents / Activity) and cleans up its effects: a modal left in the top layer
  // would keep the next page inert. It is closed quietly (the parent is not told) and the effect above shows it again when the page
  // is shown (open is still true). Runs on hide and unmount only, not when `open` changes.
  const quietClose = useRef(false);
  useLayoutEffect(() => {
    const el = ref.current;
    return () => {
      if (el?.open) { quietClose.current = true; el.close(); }
    };
  }, []);

  return (
    <dialog
      ref={ref}
      className={`mz-dialog${wide ? " mz-dialog--wide" : ""}${tone ? ` mz-dialog--${tone}` : ""}`}
      aria-labelledby={titleId}
      aria-describedby={description ? descId : undefined}
      onClose={() => {
        if (quietClose.current) { quietClose.current = false; return; }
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
            <div className="mz-dialog__title">
              {tone ? <span className="mz-dialog__badge"><Icon name={TONE_ICON[tone]} size="lg" /></span> : null}
              <div className="mz-dialog__titles">
                <h2 id={titleId} className="mz-h-feature">
                  {title}
                </h2>
                {description ? <p id={descId} className="mz-dialog__desc">{description}</p> : null}
              </div>
            </div>
            {closeButton ? (
              <button type="button" className="mz-btn mz-btn--ghost" onClick={onClose} disabled={!dismissible}>
                {closeLabel}
              </button>
            ) : null}
          </div>
          <SaidUnder dialog={mine} />
          <InDialog.Provider value={true}>{children}</InDialog.Provider>
        </div>
      ) : null}
    </dialog>
  );
}
