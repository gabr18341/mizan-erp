// Matching and keyboard model of SearchSelect (a select whose list can be searched). Pure, so it is tested without a browser.

import { dropHidden, numberTerms } from "@/lib/search/number-term";

export type SelectOption = {
  value: string;
  label: string;
  /** A code or number shown after the label (left-to-right) and searched too: an account number, an item code. */
  hint?: string;
  /** More text that finds the option but is not shown (an English name, a phone number). */
  keywords?: string;
  /** Shown but cannot be chosen (a control account). */
  disabled?: boolean;
  /** Options with the same group are listed under its heading, in the order the groups first appear. */
  group?: string;
};

const MARKS = /[ؐ-ًؚ-ٰٟۖ-ۭـ]/g; // harakat, Quranic marks, tatweel

/**
 * Folds text so the spellings a shopkeeper actually types meet the stored name: case, harakat and tatweel ignored; أ إ آ ٱ → ا,
 * ة → ه, ى → ي, ؤ → و, ئ → ي; Arabic-Indic and Persian digits → Latin; direction and joiner marks (pasted with a number) dropped.
 */
export function foldSearch(text: string): string {
  return dropHidden(text)
    .normalize("NFKC")
    .toLowerCase()
    .replace(MARKS, "")
    .replace(/[أإآٱ]/g, "ا")
    .replace(/ة/g, "ه")
    .replace(/ى/g, "ي")
    .replace(/ؤ/g, "و")
    .replace(/ئ/g, "ي")
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x06f0))
    .replace(/\s+/g, " ")
    .trim();
}

/**
 * The options that match `query`: every word of the query must appear somewhere in the label, hint or keywords (so «سكر ٥»
 * finds «سكر الأمل ٥ كيلو»). Options whose label starts with the query come first; otherwise the given order is kept.
 */
// An option's folded texts, kept per option object: a list of hundreds of accounts is folded once, not on every keystroke.
const folded = new WeakMap<SelectOption, { label: string; hint: string; words: string; hay: string }>();
function foldedOf(o: SelectOption) {
  let f = folded.get(o);
  if (!f) {
    const label = foldSearch(o.label);
    const hint = foldSearch(o.hint ?? "");
    const words = foldSearch(o.keywords ?? "");
    f = { label, hint, words, hay: `${label} ${hint} ${words}` };
    folded.set(o, f);
  }
  return f;
}

export function filterOptions(options: readonly SelectOption[], query: string): SelectOption[] {
  const q = foldSearch(query);
  if (q === "") return [...options];
  const words = q.split(" ");
  const numbers = numberTerms(q); // a phone typed with dashes, brackets or 00 for the +, against the hidden words that hold the numbers
  const starts: SelectOption[] = [];
  const rest: SelectOption[] = [];
  for (const o of options) {
    const f = foldedOf(o);
    if (!words.every((w) => f.hay.includes(w)) && !numbers.some((n) => f.words.includes(n))) continue;
    (f.label.startsWith(q) || f.hint.startsWith(q) ? starts : rest).push(o);
  }
  return [...starts, ...rest];
}

/**
 * What the open list shows for `query`: the matches (in display order, grouped), the first `limit` of them drawn, and how many match in
 * all. `shown` is the order the keyboard walks.
 */
export function visibleOptions(options: readonly SelectOption[], query: string, limit: number) {
  const matches = filterOptions(options, query);
  const groups = groupOptions(matches.slice(0, limit));
  return { groups, shown: groups.flatMap((g) => g.items), total: matches.length };
}

/**
 * The option highlighted while typing: the first one that can be chosen, so Enter or Tab takes the best match (a native select's
 * typeahead chose as you typed). Nothing is highlighted while the box is empty.
 */
export function typedActive(shown: readonly SelectOption[], query: string): number {
  return query.trim() === "" ? -1 : nextEnabled(shown, -1, 1);
}

/** The options in display order (grouped), each with its group heading if it opens one. */
export function groupOptions(options: readonly SelectOption[]): { group: string | undefined; items: SelectOption[] }[] {
  const out: { group: string | undefined; items: SelectOption[] }[] = [];
  const at = new Map<string | undefined, number>();
  for (const o of options) {
    let i = at.get(o.group);
    if (i === undefined) { i = out.length; at.set(o.group, i); out.push({ group: o.group, items: [] }); }
    out[i]!.items.push(o);
  }
  return out;
}

/** The next index that can be chosen, from `from` going `step` (±1), wrapping; -1 when none can. */
export function nextEnabled(options: readonly SelectOption[], from: number, step: 1 | -1): number {
  const n = options.length;
  for (let k = 1; k <= n; k++) {
    const i = (((from + step * k) % n) + n) % n;
    if (!options[i]!.disabled) return i;
  }
  return -1;
}

/** The option Enter or Tab takes: the highlighted one if it can be chosen, else the only one that can; -1 for none. */
function pickable(options: readonly SelectOption[], active: number): number {
  if (active >= 0 && !options[active]?.disabled) return active;
  const enabled = options.flatMap((o, i) => (o.disabled ? [] : [i]));
  return enabled.length === 1 ? enabled[0]! : -1;
}

export type SelectKeyState = { open: boolean; active: number; options: readonly SelectOption[] };
export type SelectKeyAction =
  | { type: "open"; active: number }
  | { type: "move"; active: number }
  | { type: "pick"; index: number }
  | { type: "close" }
  | { type: "none" };

/**
 * What a key does in the search box. Enter never submits the surrounding form: on a closed field it opens the list, on an open one it
 * picks the highlighted option, or the only one left. Tab picks the same way and lets the focus move on. `prevent` says whether the
 * browser's own handling must be stopped. An "open" action with active -1 means: highlight the chosen option.
 */
export function selectKey(key: string, alt: boolean, s: SelectKeyState): { action: SelectKeyAction; prevent: boolean } {
  const { open, active, options } = s;
  const first = nextEnabled(options, -1, 1);
  const last = nextEnabled(options, 0, -1);
  switch (key) {
    case "ArrowDown":
      if (!open) return { action: { type: "open", active: alt ? active : active >= 0 ? active : first }, prevent: true };
      if (alt) return { action: { type: "none" }, prevent: true };
      return { action: { type: "move", active: active < 0 ? first : nextEnabled(options, active, 1) }, prevent: true };
    case "ArrowUp":
      if (alt) return { action: open ? { type: "close" } : { type: "none" }, prevent: true };
      if (!open) return { action: { type: "open", active: active >= 0 ? active : last }, prevent: true };
      return { action: { type: "move", active: active < 0 ? last : nextEnabled(options, active, -1) }, prevent: true };
    case "Home":
    case "End":
      if (!open || options.length === 0) return { action: { type: "none" }, prevent: false };
      return { action: { type: "move", active: key === "Home" ? first : last }, prevent: true };
    case "PageDown":
    case "PageUp": {
      if (!open || active < 0) return { action: { type: "none" }, prevent: false };
      let i = active;
      for (let k = 0; k < 10; k++) {
        const j = i + (key === "PageDown" ? 1 : -1);
        if (j < 0 || j >= options.length) break;
        i = j;
      }
      if (options[i]?.disabled) i = nextEnabled(options, i, key === "PageDown" ? -1 : 1);
      return { action: { type: "move", active: i }, prevent: true };
    }
    case "Enter": {
      // a closed field opens its list: Enter never submits the form from this field (a voucher or an expense posts at once)
      if (!open) return { action: { type: "open", active: -1 }, prevent: true };
      const i = pickable(options, active);
      return { action: i >= 0 ? { type: "pick", index: i } : { type: "none" }, prevent: true };
    }
    case "Tab": {
      // leaving the field takes what was typed (the highlighted match, or the only one left); with no match the old choice stays.
      // Focus moves on as usual.
      if (!open) return { action: { type: "none" }, prevent: false };
      const i = pickable(options, active);
      return { action: i >= 0 ? { type: "pick", index: i } : { type: "close" }, prevent: false };
    }
    case "Escape":
      // only an open list swallows Escape; a closed one lets it reach a dialog around the field
      return open ? { action: { type: "close" }, prevent: true } : { action: { type: "none" }, prevent: false };
    default:
      return { action: { type: "none" }, prevent: false };
  }
}

/**
 * What the typed text chooses when the field is left (Tab or a click elsewhere) before the list could answer: the option Enter or Tab
 * would take, the first one that can be chosen among the matches or the only one left, or null (no match: the old choice stays).
 */
export function typedChoice(options: readonly SelectOption[], query: string, limit: number): SelectOption | null {
  const { shown } = visibleOptions(options, query, limit);
  const { action } = selectKey("Tab", false, { open: true, active: typedActive(shown, query), options: shown });
  return action.type === "pick" ? shown[action.index] ?? null : null;
}
