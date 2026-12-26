"use client";

import Link from "next/link";
import { useTranslations } from "next-intl";
import { usePathname } from "next/navigation";
import { useEffect, useRef, useState, useSyncExternalStore } from "react";
import { Icon } from "./Icon";
import { close, leave, renew, serverSnapshot, snapshot, subscribe, visible } from "./notify-store";
import type { Note } from "./notify-store";

const ICON = { success: "checkCircle", error: "octagon", warning: "alert" } as const;
/** how long a success stays; longer when it offers a link */
const GOES_AFTER_MS = 6000;
const LINK_GOES_AFTER_MS = 9000;
const SHOWN = 4;

/**
 * The notification centre (T014-2), once for the whole app (Providers). Screens never use it: they call useNotify(), or draw ErrorAlert.
 * Errors and warnings are announced at once and stay until closed; a success is announced politely and leaves by itself, but not while it is
 * pointed at or holds the focus. It never takes the focus: F8 goes to it, Escape closes the note the focus is in. Never on paper.
 */
export function Notifications() {
  const t = useTranslations("common.notes");
  const state = useSyncExternalStore(subscribe, snapshot, serverSnapshot);
  const box = useRef<HTMLElement>(null);
  const [all, setAll] = useState(false);
  const path = usePathname();
  useEffect(() => leave, [path]);
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const first = e.key === "F8" ? box.current?.querySelector<HTMLElement>("a, button") : null;
      if (first) { e.preventDefault(); first.focus(); }
      const at = e.key === "Escape" && box.current?.contains(e.target as Node) ? (e.target as HTMLElement).closest<HTMLElement>("[data-note]")?.dataset.note : undefined;
      if (at) close(at);
    };
    // pressed again with the same answer: the forms' notes still standing after the press are said again
    const again = (e: Event) => {
      if (e.type === "submit" || (e.target as Element | null)?.closest?.("main .mz-btn--primary:not([type=submit]), main [data-saves]")) window.setTimeout(renew);
    };
    document.addEventListener("keydown", onKey);
    document.addEventListener("submit", again, true);
    document.addEventListener("click", again, true);
    return () => {
      document.removeEventListener("keydown", onKey);
      document.removeEventListener("submit", again, true);
      document.removeEventListener("click", again, true);
    };
  }, []);

  const notes = visible(state);
  const shown = all ? notes : notes.slice(0, SHOWN);
  const more = notes.length - shown.length;
  if (all && notes.length <= SHOWN) setAll(false);
  const cards = (success: boolean) => shown.filter((n) => (n.kind === "success") === success).map((n) => <NoteCard key={n.id} note={n} closeLabel={t("close")} />);
  return (
    <section ref={box} className="mz-notes mz-no-print" aria-label={t("region")}>
      {/* both are always there: a live region is read when something is added to it, not when it arrives already full */}
      <div className="mz-notes__list" aria-live="assertive">{cards(false)}</div>
      <div className="mz-notes__list" aria-live="polite">{cards(true)}</div>
      {more > 0 ? <button type="button" className="mz-btn mz-notes__more" onClick={() => setAll(true)}>{t("more", { count: more })}</button> : null}
    </section>
  );
}

function NoteCard({ note, closeLabel }: { note: Note; closeLabel: string }) {
  const { kind, link, key } = note;
  const [held, setHeld] = useState(false);
  useEffect(() => {
    if (kind !== "success" || held) return;
    const timer = window.setTimeout(() => close(key), link ? LINK_GOES_AFTER_MS : GOES_AFTER_MS);
    return () => window.clearTimeout(timer);
  }, [kind, link, key, held]);
  return (
    <div className={`mz-note mz-note--${kind}`} data-note={key} data-kind={kind} data-testid="note"
      onPointerEnter={() => setHeld(true)} onPointerLeave={() => setHeld(false)} onFocus={() => setHeld(true)} onBlur={() => setHeld(false)}>
      <span className="mz-note__icon"><Icon name={ICON[kind]} /></span>
      <div className="mz-note__body">
        <span data-testid={note.testId}>{note.text}</span>
        {note.list?.length ? <ul className="mz-note__list">{note.list.map((x) => <li key={x}>{x}</li>)}</ul> : null}
        {link ? <Link className="mz-note__link" href={link.href} onClick={() => close(key)}>{link.label}</Link> : null}
        {note.action ? <div className="mz-note__actions">{note.action}</div> : null}
      </div>
      <button type="button" className="mz-note__close" aria-label={closeLabel} onClick={() => close(key)}><Icon name="close" size="sm" /></button>
    </div>
  );
}
