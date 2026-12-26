"use client";

import { useEffect, useImperativeHandle, useRef, useState } from "react";
import type { FormEvent, ReactNode, Ref, RefObject } from "react";
import { failing } from "@/lib/hooks/useErrorState";
import { FormMoves, WRONG } from "./Raised";

const CONTROL = "input:not([type=hidden]), select, textarea, button";
const usable = (e: HTMLElement | null | undefined): e is HTMLElement => !!e && !(e as HTMLInputElement).disabled && e.getClientRects().length > 0;

/** Moves to the first wrong field (a line of a table that is wrong: its first field), focuses it and brings it to the middle of the screen. False: none. */
export function goToWrongField(root: ParentNode | null): boolean {
  for (const e of root?.querySelectorAll<HTMLElement>(WRONG) ?? []) {
    // the line of a table says it in the row under it; a field's box and a person's row hold their controls
    const holder = e.matches(".mz-table__error") ? e.previousElementSibling : e.matches(".mz-field--error, .mz-roll__row--error") ? e : null;
    const at = holder ? [...holder.querySelectorAll<HTMLElement>(CONTROL)].find(usable) : e;
    if (!usable(at)) continue;
    at.focus({ preventScroll: true });
    if (document.activeElement !== at) return false; // a dialog still open over it
    at.scrollIntoView({ block: "center", behavior: window.matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth" });
    return true;
  }
  return false;
}

/**
 * After a press that saves: moves to the first wrong field inside `root` when the refusal ARRIVES (the state that holds it is set: useErrorState,
 * useActionMutation), however slow the line is, and though the person clicked elsewhere or answered a dialog meanwhile. No clock and no look at how the
 * button waits. It does not when he has typed in the form since. `moved`: this refusal's field has the focus now (ErrorAlert asks it).
 */
function useWrongField(root: RefObject<HTMLElement | null>) {
  const [{ look, wait, moved, typed, settle }] = useState(() => {
    let pressed = false;
    /** still inside the press itself: what the form refuses at once, whatever state it keeps it in */
    let now = false;
    let has = false;
    /** a refusal came while its field could not take the focus (its form still off, a dialog closing over it) */
    let due = false;
    /** marked before the press and never cleared since: they say nothing about this answer */
    let old = new Set<Element>();
    const marks = () => [...(root.current?.querySelectorAll(WRONG) ?? [])];
    const go = () => {
      const fresh = marks().some((m) => !old.has(m));
      has = goToWrongField(root.current) && fresh;
      due = fresh && !has;
      if (has) pressed = false;
    };
    const look = () => {
      if (!pressed) return;
      const standing = marks();
      old = new Set([...old].filter((m) => standing.includes(m)));
      const arrived = failing();
      if (arrived || due || (now && standing.some((m) => !old.has(m)))) go();
      if (arrived && due) window.setTimeout(look); // the dialog over it closes in this very render
    };
    return {
      look,
      wait: () => {
        pressed = now = true;
        has = due = false;
        old = new Set(marks());
        // pressed again on what is already marked: nothing is drawn again
        window.setTimeout(() => { now = false; if (pressed) goToWrongField(root.current); });
      },
      moved: () => { if (pressed && failing()) look(); return has; },
      typed: () => { pressed = has = due = false; },
      settle: () => { has = false; },
    };
  });
  // after every render: the marks come with the answer, in a render of the form's owner
  useEffect(look);
  useEffect(() => {
    const el = root.current;
    const pressed = (e: Event) => {
      if (el?.contains(e.target as Node) && (e.target as Element).closest("[data-saves]")) wait();
      else settle(); // another button's refusal is said, not taken for this press's
    };
    // what is typed in a dialog over the form (an approval's PIN, a reason) belongs to the same press
    const input = (e: Event) => { if ((e.target as Element).closest("dialog") === el?.closest("dialog")) typed(); };
    el?.addEventListener("input", input);
    document.addEventListener("click", pressed, true);
    return () => { el?.removeEventListener("input", input); document.removeEventListener("click", pressed, true); };
  }, [root, wait, typed, settle]);
  return { wait, moved };
}

/** A page that saves by buttons, with no form around its fields (the journal, today's attendance): the buttons say `data-saves`. */
export function SavedByButtons({ children }: { children: ReactNode }) {
  const root = useRef<HTMLDivElement>(null);
  const { moved } = useWrongField(root);
  return <div ref={root} className="mz-contents"><FormMoves.Provider value={moved}>{children}</FormMoves.Provider></div>;
}

/**
 * A form that is validated by the server (noValidate) and lays its children out as a stack. After a submit it moves to the first wrong field, as
 * soon as one is marked (a button that saves without a submit says so with `data-saves`): at once for what the form itself refuses, when the answer comes for what the server does.
 */
export function Form({ onSubmit, action, gap = "md", native = false, onChange, formRef, children }: {
  onSubmit?: (e: FormEvent<HTMLFormElement>) => void;
  /** A URL or a server action (the form then works before the page is interactive). */
  action?: string | ((formData: FormData) => void | Promise<void>);
  gap?: "md" | "lg";
  /** the browser's own checks (`required`, `type`) run before the submit */
  native?: boolean;
  onChange?: () => void; formRef?: Ref<HTMLFormElement>;
  children: ReactNode;
}) {
  const form = useRef<HTMLFormElement>(null);
  const { wait, moved } = useWrongField(form);
  useImperativeHandle(formRef, () => form.current!);
  return (
    <form ref={form} action={action} className={`mz-stack${gap === "lg" ? " mz-stack--lg" : ""}`} noValidate={!native} onChange={onChange}
      onSubmit={(e) => {
        wait();
        onSubmit?.(e);
      }}>
      <FormMoves.Provider value={moved}>{children}</FormMoves.Provider>
    </form>
  );
}
