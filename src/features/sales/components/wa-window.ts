// A window for wa.me opened INSIDE the click (E4-I8): iOS Safari and in-app browsers block a window.open that runs after an await (the
// user gesture is gone), silently. The window is opened at once, empty, and pointed at its address when the link is ready; a failure
// closes it. `noopener` cannot be passed (window.open then returns null), so the opener is cut by hand before any address is loaded.

export type PendingWindow = { go: (url: string) => boolean; close: () => void };

export function openPending(): PendingWindow {
  let w: Window | null = null;
  try {
    w = window.open("", "_blank");
    if (w) w.opener = null;
  } catch {
    w = null;
  }
  return {
    /** false = the browser refused the window: the caller shows the link to tap instead. */
    go(url: string) {
      if (!w || w.closed) return false;
      w.location.href = url;
      return true;
    },
    close() {
      if (w && !w.closed) w.close();
    },
  };
}
