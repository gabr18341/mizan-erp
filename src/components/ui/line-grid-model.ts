// Pure focus and highlight rules of LineItemsGrid and ItemPicker (testable without a DOM).

/** Where focus goes after a line is removed: the line now at the same place, else the new last line, else the add button. */
export function focusAfterRemove(removedIndex: number, remaining: number): number | "add" {
  if (remaining === 0) return "add";
  return Math.min(removedIndex, remaining - 1);
}

/** A highlighted option belongs to the results it was made on: when the results change the highlight is dropped (-1). */
export const activeFor = (active: number, madeOnKey: string, currentKey: string): number => (madeOnKey === currentKey ? active : -1);
