"use client";

import type { ReactNode } from "react";
import { Button } from "./Button";

export type NotFoundMessages = { eyebrow: string; title: string; body: string; pathLabel: string; home: string; back: string };

/**
 * The 404 screen: the big code, one plain sentence of what happened, the address that was asked for, and two ways on (home, back).
 * `inset`: drawn inside the company shell instead of over the whole viewport. `logo`: shown above the code (the brand mark) when the
 * screen stands alone. `messages` = `useUiMessages().notFound`.
 */
export function NotFound({ messages, homeHref, onBack, path, logo, inset }: {
  messages: NotFoundMessages;
  homeHref: string;
  onBack: () => void;
  /** the address that was not found, shown left-to-right (useful when reporting a broken link) */
  path?: string | null;
  logo?: ReactNode;
  inset?: boolean;
}) {
  return (
    <main className={inset ? "mz-notfound mz-notfound--inset" : "mz-notfound"}>
      <section className="mz-notfound__card" aria-labelledby="mz-notfound-title">
        {logo ? <div className="mz-notfound__logo">{logo}</div> : null}
        <p className="mz-notfound__code" aria-hidden="true">404</p>
        <p className="mz-notfound__eyebrow">{messages.eyebrow}</p>
        <h1 id="mz-notfound-title" className="mz-notfound__title">{messages.title}</h1>
        <p className="mz-notfound__body">{messages.body}</p>
        {path ? (
          <p className="mz-notfound__path">
            <span>{messages.pathLabel}</span>
            <code dir="ltr">{path}</code>
          </p>
        ) : null}
        <div className="mz-notfound__actions">
          <Button variant="primary" href={homeHref} icon="home">{messages.home}</Button>
          <Button variant="ghost" onClick={onBack}>{messages.back}</Button>
        </div>
      </section>
    </main>
  );
}
