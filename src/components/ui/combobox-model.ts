// Keyboard model of the item picker (ARIA combobox with a listbox). Pure, so it can be tested without a browser.

export type ComboState = { open: boolean; active: number; count: number; query: string };
export type ComboAction =
  | { type: "open"; index: number; prevent: boolean }
  | { type: "move"; index: number; prevent: boolean }
  | { type: "pick"; index: number; prevent: boolean }
  | { type: "submit-query"; prevent: boolean }
  | { type: "close"; prevent: boolean }
  | { type: "none"; prevent: boolean };

/**
 * What a key does. Enter never submits the surrounding form: with an option highlighted it picks it; with none (a barcode scanner
 * types the code and presses Enter at once) it asks the parent to resolve the typed text exactly (`submit-query`).
 */
export function comboAction(key: string, s: ComboState): ComboAction {
  const query = s.query.trim();
  switch (key) {
    case "ArrowDown":
      if (s.count === 0) return { type: "none", prevent: true };
      if (!s.open) return { type: "open", index: 0, prevent: true };
      return { type: "move", index: (s.active + 1) % s.count, prevent: true };
    case "ArrowUp":
      if (s.count === 0) return { type: "none", prevent: true };
      return { type: "move", index: s.active <= 0 ? s.count - 1 : s.active - 1, prevent: true };
    case "Enter":
      if (s.open && s.active >= 0 && s.active < s.count) return { type: "pick", index: s.active, prevent: true };
      if (query !== "") return { type: "submit-query", prevent: true };
      return { type: "none", prevent: true };
    case "Escape":
      // only a open list swallows Escape; a closed one lets it reach a dialog around the picker
      return s.open ? { type: "close", prevent: true } : { type: "none", prevent: false };
    default:
      return { type: "none", prevent: false };
  }
}
