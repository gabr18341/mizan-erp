"use client";

import { useEffect, useSyncExternalStore } from "react";
import type { ReactNode } from "react";
import { Icon } from "./Icon";

const EVENT = "mz-banner-dismissed";
const read = (key: string) => {
  try {
    return sessionStorage.getItem(`mz-dismissed:${key}`) === "1";
  } catch {
    return false;
  }
};
const dismiss = (key: string) => {
  try {
    sessionStorage.setItem(`mz-dismissed:${key}`, "1");
  } catch {
    /* private mode: it hides for this page only */
  }
  window.dispatchEvent(new CustomEvent(EVENT, { detail: key }));
};
const subscribe = (cb: () => void) => {
  window.addEventListener(EVENT, cb);
  return () => window.removeEventListener(EVENT, cb);
};

/**
 * A notice that is only a reminder (the trial's days, a dollar rate older than a day): it closes itself after `seconds`
 * (a thin bar under it runs down the time) and has a close button. Once closed it stays closed for this browser session;
 * a new `dismissKey` (a newer rate, another day) brings it back. Errors never use this: they stay until fixed. A reminder is never on paper.
 */
export function TimedBanner({ tone = "info", action, children, dismissKey, closeLabel, seconds = 20 }: {
  tone?: "warn" | "info";
  action?: ReactNode;
  children: ReactNode;
  dismissKey: string;
  closeLabel: string;
  seconds?: number;
}) {
  const hidden = useSyncExternalStore(subscribe, () => read(dismissKey), () => false);
  useEffect(() => {
    if (hidden) return;
    const timer = window.setTimeout(() => dismiss(dismissKey), seconds * 1000);
    return () => window.clearTimeout(timer);
  }, [hidden, dismissKey, seconds]);
  if (hidden) return null;
  return (
    <div className={`mz-banner mz-banner--${tone} mz-banner--timed mz-no-print`} role="status">
      <span className="mz-banner__text">{children}</span>
      {action}
      <button type="button" className="mz-banner__close" aria-label={closeLabel} onClick={() => dismiss(dismissKey)}>
        <Icon name="close" size="sm" />
      </button>
      <span className="mz-banner__timer" style={{ animationDuration: `${seconds}s` }} aria-hidden="true" />
    </div>
  );
}
