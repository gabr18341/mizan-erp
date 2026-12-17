"use client";

import type { ReactNode } from "react";

/** One choice of a roll-call row: pressed or not; `tone` colours it when pressed (absent = danger, leave = sand, time = tint). */
export type RollChoice = { value: string; label: string; pressed: boolean; tone?: "danger" | "sand" | "tint"; onPress: () => void; testId?: string };
export type RollRow = {
  id: string;
  title: ReactNode;
  /** a short line under the name (the code, the stored state) */
  meta?: ReactNode;
  /** true when the row is away from the default (a gold edge marks it, so the exceptions stand out while scrolling) */
  marked: boolean;
  choices: RollChoice[];
  /** what a pressed choice needs (the leave type, the minutes), under the choices */
  detail?: ReactNode;
  error?: string;
  testId?: string;
};

/**
 * A roll call: one row per person, each with a strip of square choices that a thumb reaches in one tap (44px). The default is said once
 * by the screen («everyone is present»); a row away from it gets the gold edge, so the list reads at a glance on a phone. Pressing a
 * pressed choice again releases it (back to the default). No sentence of its own.
 */
export function RollCall({ label, rows }: { label: string; rows: RollRow[] }) {
  return (
    <ul className="mz-roll" aria-label={label}>
      {rows.map((r) => (
        <li key={r.id} className={`mz-roll__row${r.marked ? " mz-roll__row--marked" : ""}${r.error ? " mz-roll__row--error" : ""}`} data-testid={r.testId}
          data-marked={r.marked ? "true" : "false"}>
          <div className="mz-roll__who">
            <span className="mz-roll__name">{r.title}</span>
            {r.meta ? <span className="mz-meta">{r.meta}</span> : null}
          </div>
          <div className="mz-roll__choices" role="group" aria-label={typeof r.title === "string" ? r.title : undefined}>
            {r.choices.map((c) => (
              <button key={c.value} type="button" className={`mz-roll__choice${c.pressed ? ` mz-roll__choice--on mz-roll__choice--${c.tone ?? "tint"}` : ""}`}
                aria-pressed={c.pressed} onClick={c.onPress} data-testid={c.testId}>
                {c.label}
              </button>
            ))}
          </div>
          {r.detail ? <div className="mz-roll__detail">{r.detail}</div> : null}
          {r.error ? <p className="mz-field__hint mz-roll__error" role="alert">{r.error}</p> : null}
        </li>
      ))}
    </ul>
  );
}
