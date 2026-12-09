// The logic of the "unsaved changes" guard, apart from React so it can be tested alone.

export type ClickFacts = { defaultPrevented: boolean; button: number; metaKey: boolean; ctrlKey: boolean; shiftKey: boolean; altKey: boolean };
export type AnchorFacts = { href: string; target: string; download: boolean };

/**
 * Where a click on a link would take the person away from this page, as a path to hand to the router; null when the click is not a
 * leave (another mouse button, a modifier key = new tab, a download, another origin or window, the same page, only the #hash changes).
 * Links that leave the site are left to `beforeunload`.
 */
export function leaveTarget(click: ClickFacts, a: AnchorFacts, here: string): string | null {
  if (click.defaultPrevented || click.button !== 0 || click.metaKey || click.ctrlKey || click.shiftKey || click.altKey) return null;
  if (a.download || (a.target && a.target !== "_self")) return null;
  let to: URL;
  let from: URL;
  try {
    to = new URL(a.href);
    from = new URL(here);
  } catch {
    return null;
  }
  if (to.origin !== from.origin) return null;
  if (to.pathname === from.pathname && to.search === from.search) return null;
  return `${to.pathname}${to.search}${to.hash}`;
}


/** Whether a form holds edits: its signature differs from the blank / stored one, and no save is under way (the save moves the page itself). */
export const hasEdits = (current: string, saved: string, busy: boolean): boolean => !busy && current !== saved;
