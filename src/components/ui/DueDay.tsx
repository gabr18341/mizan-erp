import type { ReactNode } from "react";

/** A day (or `name`, a text of its own direction) and how far it is, one under the other: `soon` in orange, `over` in red; the words say it too. */
export function DueDay({ day, name, note, tone }: { day?: string; name?: string; note?: ReactNode; tone?: "soon" | "over" }) {
  return (
    <span className="mz-due">
      {day ? <span><bdi dir="ltr">{day}</bdi></span> : null}
      {name ? <span>{name}</span> : null}
      {note ? <span className={`mz-due__note${tone ? ` mz-due__note--${tone}` : ""}`}>{note}</span> : null}
    </span>
  );
}
