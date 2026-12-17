import type { ReactNode } from "react";
import { NotFoundActions } from "./NotFoundActions";

export type NotFoundMessages = { eyebrow: string; title: string; body: string; pathLabel: string; home: string; back: string };

/**
 * The 404 screen: the big code, one plain sentence of what happened, the address that was asked for, and two ways on (home, back).
 * A server component: only NotFoundActions (the address and the two buttons) reaches the browser, so the not-found boundary every
 * company page carries adds almost no JavaScript (bundle-size budget). `inset`: drawn inside the company shell instead of over the
 * whole viewport. `logo`: shown above the code (the brand mark) when the screen stands alone. Texts: i18n `ui.notFound`.
 */
export function NotFound({ messages, logo, inset }: { messages: NotFoundMessages; logo?: ReactNode; inset?: boolean }) {
  // inside the company shell the page already sits in AppShell's <main id="main">: a second <main> would be invalid, so a div
  const Root = inset ? "div" : "main";
  return (
    <Root className={inset ? "mz-notfound mz-notfound--inset" : "mz-notfound"}>
      <section className="mz-notfound__card" aria-labelledby="mz-notfound-title">
        {logo ? <div className="mz-notfound__logo">{logo}</div> : null}
        <p className="mz-notfound__code" aria-hidden="true">404</p>
        <p className="mz-notfound__eyebrow">{messages.eyebrow}</p>
        <h1 id="mz-notfound-title" className="mz-notfound__title">{messages.title}</h1>
        <p className="mz-notfound__body">{messages.body}</p>
        <NotFoundActions pathLabel={messages.pathLabel} home={messages.home} back={messages.back} />
      </section>
    </Root>
  );
}
