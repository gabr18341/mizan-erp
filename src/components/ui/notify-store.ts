import type { ReactNode } from "react";

export type NoteKind = "success" | "error" | "warning";
type Said = { kind: NoteKind; /** several warnings of one operation: one note, a line for each */ list?: readonly string[]; link?: { label: string; href: string }; testId?: string };
export type NoteInput = Said & {
  text: ReactNode;
  action?: ReactNode;
  /** the operation it is about: the next note of the same key takes its place */
  key?: string;
  /** it belongs to a form's state (Raised): the form takes it away, and a repeated press says it again */
  bound?: boolean;
};
export type Note = NoteInput & { id: number; key: string; closed?: boolean };
type State = { notes: readonly Note[]; covered: number };

const KEEP = "mz-notes";
const KEEP_MS = 30_000;
const EMPTY: State = { notes: [], covered: 0 };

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
 * said, so successes and warnings wait in this tab for half a minute. Never an error, nor a note of a form's state.
 */
function put(notes: readonly Note[]) {
  set({ notes });
  try {
    const kept = who === null ? [] : notes.filter((n) => n.kind !== "error" && !n.bound && typeof n.text === "string")
      .map(({ kind, text, key, list, link, testId }) => ({ kind, text, key, list, link, testId }));
    if (kept.length) sessionStorage.setItem(KEEP, JSON.stringify({ who, at: Date.now(), kept }));
    else sessionStorage.removeItem(KEEP);
  } catch { /* storage is off: they last as long as the page */ }
}

export const subscribe = (f: () => void) => { subs.add(f); return () => { subs.delete(f); }; };
export const snapshot = () => state;
export const serverSnapshot = () => EMPTY;

/** What may be shown now: what stays first, then the successes, so that a success never pushes an error out of sight. */
export function visible({ notes, covered }: State): Note[] {
  if (covered) return [];
  const open = notes.filter((n) => !n.closed);
  return [...open.filter((n) => n.kind !== "success"), ...open.filter((n) => n.kind === "success")];
}

export function push(input: NoteInput): string {
  const key = input.key ?? `${input.kind}:${String(input.text)}`;
  put([{ ...input, key, id: next++ }, ...state.notes.filter((n) => n.key !== key)]);
  return key;
}
export const amend = (key: string, change: Pick<NoteInput, "action"> & { text?: ReactNode }) =>
  set({ notes: state.notes.map((n) => (n.key === key ? { ...n, ...change } : n)) });
export const remove = (key: string) => { if (state.notes.some((n) => n.key === key)) put(state.notes.filter((n) => n.key !== key)); };
/** Closed by the person. A form's own note is only put away: its error still stands. */
export const close = (key: string) => put(state.notes.flatMap((n) => (n.key !== key ? [n] : n.bound ? [{ ...n, closed: true }] : [])));
/** He pressed again and the answer is the same: it is said again. */
export const renew = () => { if (state.notes.some((n) => n.bound)) set({ notes: state.notes.map((n) => (n.bound ? { ...n, closed: false, id: next++ } : n)) }); };

/** The person left the page: an error of it does not follow him (a form's own note is taken away by the form). */
export const leave = () => { if (state.notes.some((n) => n.kind === "error" && !n.bound)) put(state.notes.filter((n) => n.kind !== "error" || n.bound)); };

/** A modal dialog covers the page: a note could be neither read nor closed, so it waits. Returns how to end it. */
export function cover(): () => void {
  set({ covered: state.covered + 1 });
  let ended = false;
  return () => { if (!ended) { ended = true; set({ covered: state.covered - 1 }); } };
}

/** The shell says whose page this is. */
export function enter(whose: string) {
  if (who === whose) return;
  const moved = who !== null;
  who = whose;
  if (moved) return put([]);
  let saved: { who: string; at: number; kept: NoteInput[] } | null = null;
  try { saved = JSON.parse(sessionStorage.getItem(KEEP) ?? "null"); } catch { /* unreadable: nothing to say */ }
  const again = saved && saved.who === whose && Date.now() - saved.at < KEEP_MS ? saved.kept : [];
  put([...state.notes, ...again.filter((k) => !state.notes.some((n) => n.key === k.key)).map((k) => ({ ...k, key: String(k.key), id: next++ }))]);
}
/** Signed out: nothing of this member is left on the screen or in the tab. */
export function forget() {
  put([]);
  who = null;
}
