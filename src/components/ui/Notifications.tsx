"use client";

import Link from "next/link";
import { useTranslations } from "next-intl";
import { usePathname } from "next/navigation";
import { useEffect, useRef, useState, useSyncExternalStore } from "react";
import { Icon } from "./Icon";
import { close, leave, serverSnapshot, snapshot, subscribe, visible } from "./notify-store";
import type { Note } from "./notify-store";

const ICON = { success: "checkCircle", error: "octagon", warning: "alert" } as const;
/** how long a success stays; longer when it offers a link */
const GOES_AFTER_MS = 6000;
const LINK_GOES_AFTER_MS = 9000;
const SHOWN = 3;
/** the till keeps F8 for «hold the invoice» */
const TILL = /^\/(pos|design\/pos)(\/|$)/;

/**
 * The notification centre (T014-2), once for the whole app (Providers). Screens never use it: they call useNotify(), or draw ErrorAlert.
 * Errors and warnings are announced at once and stay until closed; a success is announced politely and leaves by itself, but not while it is
 * pointed at or holds the focus. It never takes the focus: F8 goes to it, Escape closes the note the focus is in and gives the focus back to where
 * it was. Newest on top, three at a time (an error is never folded away); the stack scrolls inside the screen. Never on paper.
 */
export function Notifications() {
  const t = useTranslations("common.notes");
  const state = useSyncExternalStore(subscribe, snapshot, serverSnapshot);
  const box = useRef<HTMLElement>(null);
  const [all, setAll] = useState(false);
  const path = usePathname();
  useEffect(() => leave, [path]);
  /** where the focus was before F8 */
  const from = useRef<HTMLElement | null>(null);
  const back = () => { if (box.current?.contains(document.activeElement) && from.current?.isConnected) from.current.focus(); };
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const first = e.key === "F8" && !TILL.test(window.location.pathname) ? box.current?.querySelector<HTMLElement>("[data-newest] :is(a, button)") : null;
      if (first) {
        e.preventDefault();
        if (!box.current!.contains(document.activeElement)) from.current = document.activeElement as HTMLElement;
        first.focus();
      }
      const at = e.key === "Escape" && box.current?.contains(e.target as Node) ? (e.target as HTMLElement).closest<HTMLElement>("[data-note]")?.dataset.note : undefined;
      if (at) { back(); close(at); }
    };
    document.addEventListener("keydown", onKey);
    return () => {
      document.removeEventListener("keydown", onKey);
    };
  }, []);

  const notes = visible(state);
  const shown = all ? notes : notes.filter((n, i) => i < SHOWN || n.kind === "error");
  const more = notes.length - shown.length;
  if (all && notes.length <= SHOWN) setAll(false);
  // two live regions, one order on the screen: the newest first, whichever of them it is in
  const cards = (success: boolean) => shown.map((n, i) => ((n.kind === "success") === success ? <NoteCard key={n.id} note={n} place={i} closeLabel={t("close")} /> : null));
  return (
    <section ref={box} className="mz-notes mz-no-print" aria-label={t("region")}>
      {/* both are always there: a live region is read when something is added to it, not when it arrives already full */}
      <div className="mz-notes__list" aria-live="assertive">{cards(false)}</div>
      <div className="mz-notes__list" aria-live="polite">{cards(true)}</div>
      {more > 0 ? <button type="button" className="mz-btn mz-notes__more" style={{ order: SHOWN + notes.length }} onClick={() => setAll(true)}>{t("more", { count: more })}</button> : null}
    </section>
  );
}

/** how long the picture of a note that left fades (a little over its 140 ms in app.css) */
const GONE_MS = 160;

/**
 * Leaving: the note is taken off the page at the moment it always was (the store and the timers are as they were). When motion is allowed, a picture
 * of it fades for a moment where it stood: outside the live regions, hidden from screen readers and the keyboard (aria-hidden, inert), with no
 * test id, and its words drawn by CSS from an attribute, so no text search finds a note that has gone. A note that arrives takes the pictures away
 * at once (a note said again in place, or the one folded under «more»), so two of the same never stand together.
 */
function goes(card: HTMLElement | null) {
  const box = card?.closest(".mz-notes");
  box?.querySelectorAll(".mz-note--gone").forEach((g) => g.remove());
  return () => {
    if (!box || !window.matchMedia?.("(prefers-reduced-motion: no-preference)").matches) return;
    const ghost = card!.cloneNode(true) as HTMLElement;
    for (const e of [ghost, ...ghost.querySelectorAll("*")]) {
      for (const { name } of [...e.attributes]) if (name === "id" || name.startsWith("data-")) e.removeAttribute(name);
      for (const t of [...e.childNodes]) if (t.nodeType === Node.TEXT_NODE) { const s = document.createElement("span"); s.dataset.words = t.textContent!; t.replaceWith(s); }
    }
    ghost.classList.add("mz-note--gone");
    ghost.ariaHidden = "true";
    ghost.inert = true;
    box.prepend(ghost); // first in the box: in the column it keeps its place (its order) above the note that moves up into it
    window.setTimeout(() => ghost.remove(), GONE_MS);
  };
}

function NoteCard({ note, place, closeLabel }: { note: Note; place: number; closeLabel: string }) {
  const { kind, link, doc, key } = note;
  // pointed at and focused are two holds: the pointer passing over it does not end the other
  const [pointed, setPointed] = useState(false);
  const [focused, setFocused] = useState(false);
  const held = pointed || focused;
  useEffect(() => {
    if (kind !== "success" || held) return;
    const timer = window.setTimeout(() => close(key), link || doc?.href ? LINK_GOES_AFTER_MS : GOES_AFTER_MS);
    return () => window.clearTimeout(timer);
  }, [kind, link, doc?.href, key, held]);
  return (
    <div ref={goes} className={`mz-note mz-note--${kind}`} data-note={key} data-kind={kind} data-testid="note" data-newest={place ? undefined : ""} style={{ order: place }}
      onPointerEnter={() => setPointed(true)} onPointerLeave={() => setPointed(false)} onFocus={() => setFocused(true)} onBlur={() => setFocused(false)}>
      <span className="mz-note__icon"><Icon name={ICON[kind]} /></span>
      <div className="mz-note__body">
        {doc ? doc.href ? <Link className="mz-note__doc" href={doc.href}><bdi>{doc.label}</bdi></Link> : <bdi className="mz-note__doc">{doc.label}</bdi> : null}
        <span data-testid={note.testId}>{note.text}</span>
        {note.list?.length ? <ul className="mz-note__list">{note.list.map((x) => <li key={x}>{x}</li>)}</ul> : null}
        {link ? <Link className="mz-note__link" href={link.href} onClick={() => close(key)}>{link.label}</Link> : null}
        {note.action ? <div className="mz-note__actions">{note.action}</div> : null}
      </div>
      <button type="button" className="mz-note__close" aria-label={closeLabel} onClick={() => close(key)}><Icon name="close" size="sm" /></button>
    </div>
  );
}
