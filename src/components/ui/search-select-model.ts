// Matching and keyboard model of SearchSelect (a select whose list can be searched). Pure, so it is tested without a browser.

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
 * ة → ه, ى → ي, ؤ → و, ئ → ي; Arabic-Indic and Persian digits → Latin.
 */
export function foldSearch(text: string): string {
  return text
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
export function filterOptions(options: readonly SelectOption[], query: string): SelectOption[] {
  const q = foldSearch(query);
  if (q === "") return [...options];
  const words = q.split(" ");
  const starts: SelectOption[] = [];
  const rest: SelectOption[] = [];
  for (const o of options) {
    const label = foldSearch(o.label);
    const hay = `${label} ${foldSearch(o.hint ?? "")} ${foldSearch(o.keywords ?? "")}`;
    if (!words.every((w) => hay.includes(w))) continue;
    (label.startsWith(q) || foldSearch(o.hint ?? "").startsWith(q) ? starts : rest).push(o);
  }
  return [...starts, ...rest];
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

export type SelectKeyState = { open: boolean; active: number; options: readonly SelectOption[] };
export type SelectKeyAction =
  | { type: "open"; active: number }
  | { type: "move"; active: number }
  | { type: "pick"; index: number }
  | { type: "close" }
  | { type: "none" };

/**
 * What a key does in the search box. Enter never submits the surrounding form while the list is open: it picks the highlighted
 * option, or the only one left. `prevent` says whether the browser's own handling must be stopped.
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
      if (!open) return { action: { type: "none" }, prevent: false };
      if (active >= 0 && !options[active]?.disabled) return { action: { type: "pick", index: active }, prevent: true };
      const enabled = options.flatMap((o, i) => (o.disabled ? [] : [i]));
      if (enabled.length === 1) return { action: { type: "pick", index: enabled[0]! }, prevent: true };
      return { action: { type: "none" }, prevent: true };
    }
    case "Escape":
      // only an open list swallows Escape; a closed one lets it reach a dialog around the field
      return open ? { action: { type: "close" }, prevent: true } : { action: { type: "none" }, prevent: false };
    default:
      return { action: { type: "none" }, prevent: false };
  }
}
