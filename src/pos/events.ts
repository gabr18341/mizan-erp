// When the device asks for a delta (TRD 04 §3): the page becomes visible, the network comes back, or a shift opens.
// At most one request a minute; a hidden page never asks.
export type RefreshReason = "visible" | "online" | "shift_open";

type DocLike = EventTarget & { visibilityState: string };

export function createRefreshTriggers({ win, doc, now = () => Date.now(), minIntervalMs = 60_000 }: {
  win: EventTarget;
  doc: DocLike;
  now?: () => number;
  minIntervalMs?: number;
}) {
  const listeners = new Set<(reason: RefreshReason) => void>();
  let last = -Infinity;

  function fire(reason: RefreshReason) {
    if (doc.visibilityState !== "visible") return;
    const t = now();
    if (t - last < minIntervalMs) return;
    last = t;
    for (const cb of listeners) cb(reason);
  }

  const onVisible = () => fire("visible");
  const onOnline = () => fire("online");

  return {
    onRefreshTrigger(cb: (reason: RefreshReason) => void): () => void {
      if (listeners.size === 0) {
        doc.addEventListener("visibilitychange", onVisible);
        win.addEventListener("online", onOnline);
      }
      listeners.add(cb);
      return () => {
        listeners.delete(cb);
        if (listeners.size === 0) {
          doc.removeEventListener("visibilitychange", onVisible);
          win.removeEventListener("online", onOnline);
        }
      };
    },
    shiftOpened: () => fire("shift_open"),
  };
}
