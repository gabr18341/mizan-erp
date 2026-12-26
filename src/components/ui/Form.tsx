"use client";

import { useEffect, useImperativeHandle, useRef, useState } from "react";
import type { FormEvent, ReactNode, Ref, RefObject } from "react";
import { failing } from "@/lib/hooks/useErrorState";
import { FormMoves, WRONG } from "./Raised";

const CONTROL = "input:not([type=hidden]), select, textarea, button";
const usable = (e: HTMLElement | null | undefined): e is HTMLElement => !!e && !(e as HTMLInputElement).disabled && e.getClientRects().length > 0;

/** a field that is typed in or chosen from: keys pressed in it change what it holds */
const editable = (e: Element | null): boolean => !!e && ((e as HTMLElement).isContentEditable
  || e.matches("textarea, select, input:not([type=button], [type=submit], [type=reset], [type=image], [type=checkbox], [type=radio], [type=file])"));

/** The first wrong field that can take the focus (a line of a table that is wrong: its first field). */
function wrongField(root: ParentNode | null): HTMLElement | undefined {
  for (const e of root?.querySelectorAll<HTMLElement>(WRONG) ?? []) {
    // the line of a table says it in the row under it; a field's box and a person's row hold their controls
    const holder = e.matches(".mz-table__error") ? e.previousElementSibling : e.matches(".mz-field--error, .mz-roll__row--error") ? e : null;
    const at = holder ? [...holder.querySelectorAll<HTMLElement>(CONTROL)].find(usable) : e;
    if (usable(at)) return at;
  }
}

/** Moves to the first wrong field, focuses it and brings it to the middle of the screen. False: none, or a dialog is still open over it. */
export function goToWrongField(root: ParentNode | null): boolean {
  const at = wrongField(root);
  at?.focus({ preventScroll: true });
  if (!at || document.activeElement !== at) return false;
  at.scrollIntoView({ block: "center", behavior: window.matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth" });
  return true;
}

/**
 * After a press that saves: moves to the first wrong field inside `root` when the refusal ARRIVES (the state that holds it is set: useErrorState,
 * useActionMutation), however slow the line is, and though the person clicked elsewhere or answered a dialog meanwhile. No clock and no look at how the
 * button waits. It never takes the focus from someone who is writing (fix round 3): anything typed or pasted since, anywhere on the page, ends the wait, and
 * so does a focus that stands, when the refusal comes, in another field than at the send (Enter sends from a field); the refusal is then said. `moved`: this refusal's field has the focus now
 * (ErrorAlert asks it).
 */
function useWrongField(root: RefObject<HTMLElement | null>) {
  const [{ look, wait, moved, wrote, clicked, shown }] = useState(() => {
    let pressed = false;
    /** still inside the press itself: what the form refuses at once, whatever state it keeps it in */
    let now = false;
    let has = false;
    /** a refusal came while its field could not take the focus (its form still off, a dialog closing over it) */
    let due = false;
    /** marked before the press and never cleared since: they say nothing about this answer */
    let old = new Set<Element>();
    /** the dialogs that open now belong to this press (a question before it is sent, an approval), until another button of the page is pressed */
    let own = true;
    /** where the focus stood when it was sent */
    let from: Element | null = null;
    /** the page has just been shown again (it was left meanwhile): the browser puts its scroll back after us */
    let back = false;
    const inOwnDialog = (e: Element | null) => own && !!e?.closest("dialog") && e.closest("dialog") !== root.current?.closest("dialog");
    const end = () => { pressed = has = due = false; };
    const marks = () => [...(root.current?.querySelectorAll(WRONG) ?? [])];
    const go = () => {
      const at = document.activeElement;
      if (!now && editable(at) && at !== from && !inOwnDialog(at) && at !== wrongField(root.current)) return end();
      const fresh = marks().some((m) => !old.has(m));
      has = goToWrongField(root.current) && fresh;
      due = fresh && !has;
      if (has) pressed = false;
      if (has && back) window.setTimeout(() => { if (document.activeElement === wrongField(root.current)) document.activeElement?.scrollIntoView({ block: "center" }); }, 100);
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
        pressed = now = own = true;
        has = due = false;
        from = document.activeElement;
        old = new Set(marks());
        // pressed again on what is already marked: nothing is drawn again
        window.setTimeout(() => { now = false; if (pressed) goToWrongField(root.current); });
      },
      moved: () => { if (pressed && failing()) look(); return has; },
      wrote: (e: Event) => { if (!inOwnDialog(e.target as Element)) end(); },
      clicked: (e: Event) => {
        has = false; // another button's refusal is said, not taken for this press's
        const at = e.target as Element;
        if (!at.closest("dialog") && at.closest("a, button, [role=button]")) own = false;
      },
      shown: () => { back = true; window.setTimeout(() => { back = false; }); },
    };
  });
  useEffect(shown, [shown]);
  // after every render: the marks come with the answer, in a render of the form's owner
  useEffect(look);
  useEffect(() => {
    const el = root.current;
    const pressed = (e: Event) => {
      if (el?.contains(e.target as Node) && (e.target as Element).closest("[data-saves]")) wait();
      else clicked(e);
    };
    // `input` is every edit: keys, paste, cut, a drop, a choice of a list
    document.addEventListener("input", wrote, true);
    document.addEventListener("compositionstart", wrote, true);
    document.addEventListener("click", pressed, true);
    return () => {
      document.removeEventListener("input", wrote, true);
      document.removeEventListener("compositionstart", wrote, true);
      document.removeEventListener("click", pressed, true);
    };
  }, [root, wait, wrote, clicked]);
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
  // the screen empties its form when the answer comes (form.reset()): what the person has written since he sent it is of the next record, and stays
  const since = useRef<Set<HTMLInputElement> | null>(null);
  return (
    <form ref={form} action={action} className={`mz-stack${gap === "lg" ? " mz-stack--lg" : ""}`} noValidate={!native} onChange={onChange}
      onInput={(e) => since.current?.add(e.target as HTMLInputElement)}
      onReset={() => {
        const kept = [...since.current ?? []].filter((el) => el.type !== "file").map((el) => [el, el.value, el.checked] as const);
        since.current = null;
        queueMicrotask(() => kept.forEach(([el, value, checked]) => { if (/^(checkbox|radio)$/.test(el.type)) el.checked = checked; else el.value = value; }));
      }}
      onSubmit={(e) => {
        wait();
        since.current = new Set();
        onSubmit?.(e);
      }}>
      <FormMoves.Provider value={moved}>{children}</FormMoves.Provider>
    </form>
  );
}
