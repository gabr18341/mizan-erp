"use client";

import { useEffect, useImperativeHandle, useRef } from "react";
import type { FormEvent, ReactNode, Ref } from "react";
import { WRONG } from "./Raised";

const CONTROL = "input:not([type=hidden]), select, textarea, button";
const usable = (e: HTMLElement | null | undefined): e is HTMLElement => !!e && !(e as HTMLInputElement).disabled && e.getClientRects().length > 0;

/** Moves to the first wrong field (a line of a table that is wrong: its first field), focuses it and brings it to the middle of the screen. False: none. */
export function goToWrongField(root: ParentNode | null): boolean {
  for (const e of root?.querySelectorAll<HTMLElement>(WRONG) ?? []) {
    const at = e.matches(".mz-table__error") ? [...(e.previousElementSibling?.querySelectorAll<HTMLElement>(CONTROL) ?? [])].find(usable) : e;
    if (!usable(at)) continue;
    at.focus({ preventScroll: true });
    at.scrollIntoView({ block: "center", behavior: window.matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth" });
    return true;
  }
  return false;
}

/**
 * A form that is validated by the server (noValidate) and lays its children out as a stack. After a submit it moves to the first wrong field, as
 * soon as one is marked (a button that saves without a submit says so with `data-saves`): at once for what the form itself refuses, after the answer for what the server does. It stops waiting when the person types.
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
  const waiting = useRef(false);
  useImperativeHandle(formRef, () => form.current!);
  const wait = () => {
    waiting.current = true;
    window.setTimeout(look); // pressed again on what is already marked: nothing is drawn again
  };
  const look = () => {
    if (waiting.current && !form.current?.querySelector('[aria-busy="true"]') && goToWrongField(form.current)) waiting.current = false;
  };
  // after every render while it waits: the marks come with the answer, in a render of the form's owner
  useEffect(look);
  useEffect(() => {
    const el = form.current;
    const onClick = (e: Event) => { if ((e.target as Element).closest("[data-saves]")) wait(); };
    el?.addEventListener("click", onClick);
    return () => el?.removeEventListener("click", onClick);
  });
  return (
    <form ref={form} action={action} className={`mz-stack${gap === "lg" ? " mz-stack--lg" : ""}`} noValidate={!native} onChange={onChange}
      onInput={() => { waiting.current = false; }}
      onSubmit={(e) => {
        onSubmit?.(e);
        wait();
      }}>
      {children}
    </form>
  );
}
