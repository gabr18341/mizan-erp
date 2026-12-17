// When the till may put the focus back in the scan field (focusScan runs 30 ms after it is asked for). Pure, so it is unit-tested.

/**
 * May the delayed focusScan take the focus now? `from` = the focused element when it was asked for, `now` = the focused element when it
 * runs. F1 (force) always may. After a touch it never does (no soft keyboard; the next scanner key is redirected instead). And it does
 * not when the focus moved meanwhile into ANOTHER text field: a click on the new line's quantity right after tapping its card (CI, review
 * I3: the field got the focus, the scan field took it back in the middle of typing, and the typed quantity went into the search).
 */
export function scanMayTakeFocus(o: { force: boolean; touch: boolean; from: unknown; now: unknown; scan: unknown; nowTakesText: boolean }): boolean {
  if (o.force) return true;
  if (o.touch) return false;
  return !(o.now !== o.from && o.now !== o.scan && o.nowTakesText);
}
