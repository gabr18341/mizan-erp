"use client";

import { useCallback, useEffect, useRef, useState } from "react";
import { SocialLinks } from "./social-icons";

type Item = { href: string; label: string; current?: boolean };

type Props = {
  items: Item[];
  brandHref: string;
  brandLabel: string;
  signup: { href: string; label: string };
  whatsapp: { href: string; label: string };
  other: { href: string; label: string; lang: string; aria: string };
  labels: { open: string; close: string; menu: string; follow: string };
};

/**
 * The phone and tablet menu: a button in the header opens a panel from the side with the page links, the two
 * actions, the language switch and the social accounts. Escape, the backdrop, the close button and any link
 * close it; focus stays inside while it is open and goes back to the button after.
 */
export function MobileMenu({ items, brandHref, brandLabel, signup, whatsapp, other, labels }: Props) {
  const [open, setOpen] = useState(false);
  const toggleRef = useRef<HTMLButtonElement>(null);
  const panelRef = useRef<HTMLDivElement>(null);
  const closeRef = useRef<HTMLButtonElement>(null);

  const close = useCallback((refocus = true) => {
    setOpen(false);
    if (refocus) toggleRef.current?.focus({ preventScroll: true });
  }, []);

  useEffect(() => {
    const html = document.documentElement;
    html.classList.toggle("menu-open", open);
    if (!open) return;
    closeRef.current?.focus({ preventScroll: true });
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") return close();
      if (e.key !== "Tab" || !panelRef.current) return;
      const f = [...panelRef.current.querySelectorAll<HTMLElement>("a[href],button")];
      const first = f[0], last = f[f.length - 1];
      if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
      else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
    };
    const wide = matchMedia("(min-width: 1081px)");
    const onWide = () => wide.matches && close(false);
    document.addEventListener("keydown", onKey);
    wide.addEventListener("change", onWide);
    return () => {
      html.classList.remove("menu-open");
      document.removeEventListener("keydown", onKey);
      wide.removeEventListener("change", onWide);
    };
  }, [open, close]);

  return (
    <>
      <button
        ref={toggleRef}
        type="button"
        className="burger"
        aria-expanded={open}
        aria-controls="mmenu"
        aria-label={labels.open}
        onClick={() => setOpen(true)}
      >
        <span aria-hidden="true" /><span aria-hidden="true" />
      </button>
      <div className={`mm${open ? " open" : ""}`} inert={!open}>
        <div className="mm-bg" onClick={() => close()} aria-hidden="true" />
        <div ref={panelRef} id="mmenu" className="mm-panel" role="dialog" aria-modal="true" aria-label={labels.menu}>
          <div className="mm-top">
            <a className="brand" href={brandHref} aria-label={brandLabel} onClick={() => close(false)}><svg className="logo" viewBox="0 0 932 539" aria-hidden="true"><use href="#i-logo" /></svg></a>
            <button ref={closeRef} type="button" className="mm-close" aria-label={labels.close} onClick={() => close()}>
              <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" /></svg>
            </button>
          </div>
          <nav aria-label={labels.menu}>
            <ul className="mm-links">
              {items.map((it, i) => (
                <li key={it.href} style={{ "--i": i } as React.CSSProperties}>
                  <a href={it.href} aria-current={it.current ? "page" : undefined} onClick={() => close(false)}>
                    <span className="mm-n" aria-hidden="true">{String(i + 1).padStart(2, "0")}</span>
                    <span className="mm-l">{it.label}</span>
                    <svg aria-hidden="true" className="flip"><use href="#i-arrow" /></svg>
                  </a>
                </li>
              ))}
            </ul>
          </nav>
          <div className="mm-foot" style={{ "--i": items.length } as React.CSSProperties}>
            <div className="mm-ctas">
              <a className="btn lg gold" href={signup.href}><svg aria-hidden="true" className="flip"><use href="#i-arrow" /></svg><span className="lbl">{signup.label}</span></a>
              <a className="btn lg ghost" href={whatsapp.href} target="_blank" rel="noopener"><svg aria-hidden="true"><use href="#i-wa" /></svg><span className="lbl">{whatsapp.label}</span></a>
            </div>
            <div className="mm-row">
              <SocialLinks label={labels.follow} className="soc" />
              <a className="mm-lang" href={other.href} hrefLang={other.lang} lang={other.lang} aria-label={other.aria}>{other.label}</a>
            </div>
          </div>
        </div>
      </div>
    </>
  );
}
