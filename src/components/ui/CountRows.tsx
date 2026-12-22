"use client";

import Link from "next/link";
import type { ReactNode } from "react";
import { Icon } from "./Icon";

export type CountRow = { key: string; label: ReactNode; count: ReactNode | null; href?: string; onSelect?: () => void };

/** Ruled rows, each a way somewhere: a link (href; onSelect runs too) or a button (onSelect), with its label and an optional count. */
export function CountRows({ rows, testId }: { rows: CountRow[]; testId?: string }) {
  return (
    <ul className="mz-alerts" data-testid={testId}>
      {rows.map((r) => {
        const body = (
          <>
            <span className="mz-alerts__label">{r.label}</span>
            {r.count === null ? null : <bdi className="mz-alerts__count">{r.count}</bdi>}
            <Icon name="chevron" size="sm" flip />
          </>
        );
        return (
          <li key={r.key}>
            {r.href ? (
              <Link href={r.href} className="mz-alerts__row" onClick={r.onSelect} data-row={r.key}>{body}</Link>
            ) : (
              <button type="button" className="mz-alerts__row" onClick={r.onSelect} data-row={r.key}>{body}</button>
            )}
          </li>
        );
      })}
    </ul>
  );
}
