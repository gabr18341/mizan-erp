// When a «new record» form is rebuilt (FreshForm, T005 final fix wave 2; T007 T7-F). Pure, so the rule is tested without a DOM.
//
// Next keeps a visited page alive but hidden (cacheComponents / Activity) and runs its layout effects again when it is shown. The
// first run is the mount; a later run is the page shown again. Only a form that created its record starts over: a draft the user
// left half-filled, a refused or a failed save, keeps every value.

export type FreshState = { shown: boolean; created: boolean; generation: number };

export const FRESH_START: FreshState = { shown: false, created: false, generation: 0 };

/** The form saved a NEW record (never an edit, never a refused or failed save). */
export function markCreated(s: FreshState): FreshState {
  return { ...s, created: true };
}

/** The layout effect ran: the mount, or the hidden page shown again. A new generation remounts the form (a new key). */
export function shownAgain(s: FreshState): FreshState {
  if (s.shown && s.created) return { shown: true, created: false, generation: s.generation + 1 };
  return { ...s, shown: true };
}
