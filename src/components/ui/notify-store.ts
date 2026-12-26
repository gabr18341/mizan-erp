import type { ReactNode } from "react";

export type NoteKind = "success" | "error" | "warning";
/** The document a note is about: shown first, by its number, as a link where it has a page. */
export type NoteDoc = { id: string; label: string; href?: string };
type Said = { kind: NoteKind; /** several warnings of one operation: one note, a line for each */ list?: readonly string[]; link?: { label: string; href: string }; doc?: NoteDoc; testId?: string };
export type NoteInput = Said & {
  text: ReactNode;
  action?: ReactNode;
  /** the operation it is about: the next note of the same key takes its place */
  key?: string;
  /** it belongs to a form's state (Raised): the form takes it away, and a repeated press says it again */
  bound?: boolean;
};
export type Note = NoteInput & { id: number; key: string; at: number; closed?: boolean; /** a red one raised under this open dialog: said inside it */ under?: symbol };
type State = { notes: readonly Note[]; covers: readonly symbol[] };

const KEEP = "mz-notes";
const KEEP_MS = 30_000;
const EMPTY: State = { notes: [], covers: [] };

// One list for the page's life: it outlives a move to another page (router.push), which is how «سُجّل» reaches the document's page.
let state = EMPTY;
let next = 1;
/** the member and the company whose notes these are; null outside the shell */
let who: string | null = null;
const subs = new Set<() => void>();

function set(change: Partial<State>) {
  state = { ...state, ...change };
  subs.forEach((f) => f());
}
/**
 * A refresh whose request failed loads the document again (Next's own fallback), and with it goes this list: what was DONE must still be
 * said, so successes and warnings wait in this tab for half a minute from when each was raised (reading them again does not start it over; then
 * they are taken out of the tab). Never an error, nor a note of a form's state.
 */
let purge: ReturnType<typeof setTimeout> | undefined;
function put(notes: readonly Note[]) {
  set({ notes });
  keep();
}
function keep() {
  clearTimeout(purge);
  try {
    const kept = who === null ? [] : state.notes.filter((n) => Date.now() - n.at < KEEP_MS && n.kind !== "error" && !n.bound && typeof n.text === "string")
      .map(({ kind, text, key, at, list, link, doc, testId }) => ({ kind, text, key, at, list, link, doc, testId }));
    if (kept.length) {
      sessionStorage.setItem(KEEP, JSON.stringify({ who, kept }));
      purge = setTimeout(keep, Math.min(...kept.map((n) => n.at)) + KEEP_MS - Date.now());
    }
    else sessionStorage.removeItem(KEEP);
  } catch { /* storage is off: they last as long as the page */ }
}

export const subscribe = (f: () => void) => { subs.add(f); return () => { subs.delete(f); }; };
export const snapshot = () => state;
export const serverSnapshot = () => EMPTY;

/** What may be shown on the page now, the newest first. */
export const visible = ({ notes, covers }: State): readonly Note[] => (covers.length ? [] : notes.filter((n) => !n.closed));
/** What this open dialog says for the page under it. */
export const under = ({ notes }: State, dialog: symbol): readonly Note[] => notes.filter((n) => n.under === dialog && !n.closed);

export function push(input: NoteInput): string {
  const key = input.key ?? `${input.kind}:${String(input.text)}`;
  put([{ ...input, key, id: next++, at: Date.now(), under: input.kind === "error" ? state.covers.at(-1) : undefined }, ...state.notes.filter((n) => n.key !== key)]);
  return key;
}
export const amend = (key: string, change: Pick<NoteInput, "action"> & { text?: ReactNode }) =>
  set({ notes: state.notes.map((n) => (n.key === key ? { ...n, ...change } : n)) });
export const remove = (key: string) => { if (state.notes.some((n) => n.key === key)) put(state.notes.filter((n) => n.key !== key)); };
/** Closed by the person. A form's own note is only put away: its error still stands. */
export const close = (key: string) => put(state.notes.flatMap((n) => (n.key !== key ? [n] : n.bound ? [{ ...n, closed: true }] : [])));
export const isClosed = (key: string) => state.notes.some((n) => n.key === key && n.closed);
/** He pressed again and the answer is the same: it is said again. */
export const renew = () => { if (state.notes.some((n) => n.bound)) set({ notes: state.notes.map((n) => (n.bound ? { ...n, closed: false, id: next++ } : n)) }); };

/** The person left the page: an error of it does not follow him (a form's own note is taken away by the form). */
export const leave = () => { if (state.notes.some((n) => n.kind === "error" && !n.bound)) put(state.notes.filter((n) => n.kind !== "error" || n.bound)); };

/** A modal dialog covers the page: a note could be neither read nor closed, so it waits; a refusal is said in the dialog. Returns how to end it. */
export function cover(dialog: symbol = Symbol()): () => void {
  set({ covers: [...state.covers, dialog] });
  return () => { if (state.covers.includes(dialog)) set({ covers: state.covers.filter((d) => d !== dialog) }); };
}

/** The shell says whose page this is. */
export function enter(whose: string) {
  if (who === whose) return;
  const moved = who !== null;
  who = whose;
  if (moved) return put([]);
  let saved: { who: string; kept: Note[] } | null = null;
  try { saved = JSON.parse(sessionStorage.getItem(KEEP) ?? "null"); } catch { /* unreadable: nothing to say */ }
  const again = saved && saved.who === whose ? saved.kept.filter((n) => Date.now() - n.at < KEEP_MS) : [];
  put([...state.notes, ...again.filter((k) => !state.notes.some((n) => n.key === k.key)).map((k) => ({ ...k, key: String(k.key), id: next++ }))]);
}
/** Signed out: nothing of this member is left on the screen or in the tab. */
export function forget() {
  put([]);
  who = null;
}
