"use client";

import { useEffect, useRef } from "react";
import Image from "next/image";
import { usePathname } from "next/navigation";
import gsap from "gsap";
import { ScrollTrigger } from "gsap/ScrollTrigger";
import { DrawSVGPlugin } from "gsap/DrawSVGPlugin";
import type { FabStrings } from "@/i18n/fab";

const wa = (number: string, text: string) => `https://wa.me/${number}?text=${encodeURIComponent(text)}`;

/* The site's WhatsApp mark (sprite i-wa), inline so the button works on every page. */
function WaGlyph() {
  return (
    <svg viewBox="0 0 24 24" aria-hidden="true">
      <path d="M4 20l1.3-3.9A8 8 0 1 1 8 18.8z" fill="none" stroke="currentColor" strokeWidth="1.9" strokeLinejoin="round" />
      <path d="M9.2 8.6c.2-.5.6-.5.9-.5h.4c.2 0 .4.1.5.4l.6 1.5c.1.2 0 .4-.1.6l-.5.6c.4.8 1.2 1.6 2 2l.6-.5c.2-.1.4-.2.6-.1l1.5.6c.3.1.4.3.4.5v.4c0 .3 0 .7-.5.9-.6.3-1.7.4-3.2-.5a8 8 0 0 1-2.8-2.8c-.9-1.5-.8-2.6-.4-3.1z" fill="currentColor" />
    </svg>
  );
}

function CloseGlyph() {
  return (
    <svg viewBox="0 0 24 24" aria-hidden="true">
      <path d="M6 6l12 12M18 6L6 18" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" />
    </svg>
  );
}

/**
 * Floating WhatsApp button on every page. Without JavaScript it is a plain link to the sales chat.
 * With it, the button opens a small chat panel (greeting, an invoice preview, quick questions that
 * pre-fill a message), by itself the first time it appears in a visit. Its main link is there from the
 * first moment, before the greeting plays. The button's square ring fills with the page's scroll, and a preview card peeks out
 * and fills message by message while the visitor scrolls through the WhatsApp section; its own close button puts it away for the visit.
 * Reduced motion: no scroll motion and no peek; the panel opens and closes at once.
 */
function Fab({ s, number, text }: { s: FabStrings; number: string; text: string }) {
  const rootRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const root = rootRef.current;
    if (!root) return;
    const q = <T extends Element = HTMLElement>(sel: string) => root.querySelector<T>(sel)!;
    const qa = <T extends Element = HTMLElement>(sel: string) => [...root.querySelectorAll<T>(sel)];
    const btn = q<HTMLAnchorElement>(".wf-btn");
    const panel = q(".wf-panel");
    const closeBtn = q<HTMLButtonElement>(".wf-x");
    const peek = q(".wf-peek");
    const peekClose = q<HTMLButtonElement>(".wf-pk-x");
    const msgs = qa(".wf-msg");
    const typing = q(".wf-typing");
    const reduce = matchMedia("(prefers-reduced-motion: reduce)").matches;
    const rtl = document.documentElement.dir === "rtl";
    // Panel and peek grow out of the button's corner: bottom-left in Arabic, bottom-right in English.
    const origin = `${rtl ? "left" : "right"} bottom`;
    const shut = rtl ? "inset(100% 100% 0% 0%)" : "inset(100% 0% 0% 100%)";
    const ac = new AbortController();
    const on = (t: EventTarget, type: string, fn: (e: never) => void) =>
      t.addEventListener(type, fn as EventListener, { signal: ac.signal });

    btn.setAttribute("role", "button");
    btn.setAttribute("aria-expanded", "false");
    btn.setAttribute("aria-controls", panel.id);
    root.classList.add("wf-js");

    gsap.registerPlugin(ScrollTrigger, DrawSVGPlugin);
    let isOpen = false;
    let played = reduce;
    let openTl: gsap.core.Timeline | null = null;
    let arrive: ScrollTrigger | null = null;
    let leave = () => {};

    /* the panel opens by itself once in a visit, when the button appears; whoever closes it is not asked again.
       On a phone it would cover the hero's scale while that plays, so there it waits for it (or for the reader to scroll past). */
    let waiting: gsap.core.Tween | null = null;
    const seen = () => { try { const was = sessionStorage.getItem("wf-auto"); sessionStorage.setItem("wf-auto", "1"); return !!was; } catch { return true; } };
    const autoOpen = () => {
      waiting?.kill();
      if (isOpen || (arrive && arrive.scroll() < arrive.start)) return;
      const scale = document.querySelector("[data-weighing]")?.getBoundingClientRect();
      if (scale && scale.bottom > 0 && scale.top < innerHeight) waiting = gsap.delayedCall(0.2, autoOpen);
      else if (!seen()) openPanel(false);
    };

    /* the preview card, once closed, stays away for the rest of the visit (in this page even where storage is refused) */
    let peekTl: gsap.core.Timeline | null = null;
    const peekClosed = () => { try { return !!sessionStorage.getItem("wf-peek"); } catch { return false; } };
    const closePeek = () => {
      try { sessionStorage.setItem("wf-peek", "1"); } catch { /* private mode */ }
      peekTl?.scrollTrigger?.kill();
      peekTl?.kill();
      peekTl = null;
      root.classList.remove("wf-unread");
      if (peek.contains(document.activeElement)) btn.focus({ preventScroll: true });
      gsap.to(peek, { autoAlpha: 0, scale: 0.85, y: 12, duration: 0.25, ease: "power2.in", overwrite: true });
    };

    const ctx = gsap.context(() => {
      if (!reduce) msgs.forEach((m) => (m.hidden = true));

      /* ===== the button arrives after the first half screen ===== */
      const show = () => { gsap.to(btn, { autoAlpha: 1, scale: 1, y: 0, duration: 0.6, ease: "back.out(1.7)", overwrite: true }); waiting = gsap.delayedCall(0, autoOpen); };
      const hide = () => !isOpen && gsap.to(btn, { autoAlpha: 0, scale: 0.4, y: 24, duration: 0.3, ease: "power2.in", overwrite: true });
      const half = () => Math.min(innerHeight * 0.5, ScrollTrigger.maxScroll(window) * 0.3);
      if (reduce || ScrollTrigger.maxScroll(window) < 240) {
        gsap.set(btn, { autoAlpha: 1 });
        ScrollTrigger.create({ start: half, end: "max", once: true, onEnter: () => { waiting = gsap.delayedCall(0, autoOpen); } });
      } else {
        gsap.set(btn, { autoAlpha: 0, scale: 0.4, y: 24 });
        arrive = ScrollTrigger.create({ start: half, end: "max", onEnter: show, onLeaveBack: hide });
        leave = hide;
      }
      if (reduce) return;

      /* ===== the square ring fills with the page ===== */
      const ring = q<SVGRectElement>(".wf-prog");
      gsap.fromTo(ring, { drawSVG: "0%" }, { drawSVG: "100%", ease: "none", scrollTrigger: { start: 0, end: "max", scrub: 0.4 } });

      if (peekClosed()) return;

      /* ===== the preview peeks out and fills while the WhatsApp section scrolls by ===== */
      const section = document.querySelector(".wa");
      const span = section
        ? { trigger: section, start: "top 60%", end: "bottom 35%" }
        : { start: () => ScrollTrigger.maxScroll(window) * 0.2, end: () => ScrollTrigger.maxScroll(window) * 0.55 };
      const pDots = q(".wf-pk-typing"), pMsg = q(".wf-pk-msg"), pCard = q(".wf-pk-card"), pBar = q(".wf-pk-bar i"), pCta = q(".wf-pk-cta");
      gsap.set(peek, { autoAlpha: 0, scale: 0.6, y: 20, transformOrigin: origin });
      gsap.set([pMsg, pCard, pCta], { autoAlpha: 0, y: 10 });
      gsap.set(pDots, { autoAlpha: 0 });
      gsap.set(pBar, { scaleX: 0, transformOrigin: rtl ? "right" : "left" });
      peekTl = gsap
        .timeline({ scrollTrigger: { ...span, scrub: 0.6 }, defaults: { ease: "none" } })
        .to(peek, { autoAlpha: 1, scale: 1, y: 0, duration: 1, ease: "back.out(1.4)" })
        .to(pDots, { autoAlpha: 1, duration: 0.3 })
        .to(pDots, { autoAlpha: 0, duration: 0.3 }, "+=0.6")
        .to(pMsg, { autoAlpha: 1, y: 0, duration: 0.7, ease: "power2.out" })
        .call(() => root.classList.add("wf-unread"))
        .fromTo(pCard, { clipPath: "inset(0% 0% 100% 0%)" }, { autoAlpha: 1, y: 0, clipPath: "inset(0% 0% 0% 0%)", duration: 0.8, ease: "power2.out" })
        .to(pBar, { scaleX: 1, duration: 1.4 })
        .to(pCta, { autoAlpha: 1, y: 0, duration: 0.6, ease: "power2.out" })
        .to({}, { duration: 1.2 })
        .to(peek, { autoAlpha: 0, scale: 0.85, y: 12, duration: 0.8, ease: "power2.in" });
    }, root);

    /* ===== open and close the panel ===== */
    const chat = (tl: gsap.core.Timeline) => {
      msgs.forEach((m, i) => {
        tl.call(() => { typing.hidden = false; })
          .fromTo(typing, { autoAlpha: 0, y: 6 }, { autoAlpha: 1, y: 0, duration: 0.2 })
          .to({}, { duration: i === 0 ? 0.35 : 0.55 })
          .call(() => { typing.hidden = true; m.hidden = false; })
          .fromTo(m, { autoAlpha: 0, y: 14, scale: 0.94, transformOrigin: rtl ? "right bottom" : "left bottom" }, { autoAlpha: 1, y: 0, scale: 1, duration: 0.4, ease: "back.out(1.6)" });
        const shot = m.querySelector("img");
        if (shot) tl.fromTo(shot, { clipPath: "inset(0% 0% 100% 0%)", scale: 1.08 }, { clipPath: "inset(0% 0% 0% 0%)", scale: 1, duration: 0.6, ease: "expo.out" }, "<0.1");
      });
    };

    const openPanel = (takeFocus: boolean) => {
      if (isOpen) return;
      isOpen = true;
      seen(); // opened by hand: not again by itself
      panel.hidden = false;
      btn.setAttribute("aria-expanded", "true");
      btn.setAttribute("aria-label", s.close);
      root.classList.add("wf-open");
      root.classList.remove("wf-unread");
      if (takeFocus) closeBtn.focus({ preventScroll: true });
      if (reduce) return;
      openTl?.kill();
      const tl = gsap.timeline({ defaults: { ease: "power3.out" } });
      tl.fromTo(panel, { clipPath: shut, y: 18 }, { clipPath: "inset(0% 0% 0% 0%)", y: 0, duration: 0.45, ease: "expo.out" })
        .from(qa(".wf-head > *"), { y: 10, autoAlpha: 0, stagger: 0.06, duration: 0.35 }, "-=0.3");
      if (!played) { chat(tl); played = true; }
      // then glide the chat down so the quick questions come into view, as a messenger does
      const body = q(".wf-body");
      tl.to(body, { scrollTop: () => body.scrollHeight - body.clientHeight, duration: 0.7, ease: "power2.inOut" }, "+=0.15");
      openTl = tl;
    };

    const closePanel = (focusButton: boolean) => {
      if (!isOpen) return;
      isOpen = false;
      btn.setAttribute("aria-expanded", "false");
      btn.setAttribute("aria-label", s.open);
      root.classList.remove("wf-open");
      if (focusButton) btn.focus({ preventScroll: true });
      if (arrive && arrive.scroll() < arrive.start) leave(); // scrolled back to the top while it was open
      if (reduce) { panel.hidden = true; return; }
      openTl?.progress(1).kill();
      typing.hidden = true;
      msgs.forEach((m) => { m.hidden = false; gsap.set(m, { clearProps: "all" }); });
      openTl = gsap.timeline().to(panel, { clipPath: shut, y: 12, duration: 0.32, ease: "power2.in", onComplete: () => { panel.hidden = true; } });
    };

    on(btn, "click", (e: MouseEvent) => {
      e.preventDefault();
      if (isOpen) closePanel(true);
      else openPanel(true);
    });
    on(peek, "click", () => openPanel(true));
    on(peekClose, "click", (e: MouseEvent) => { e.stopPropagation(); closePeek(); }); // not a tap on the card, which opens the chat
    on(closeBtn, "click", () => closePanel(true));
    on(document, "keydown", (e: KeyboardEvent) => { if (e.key === "Escape" && isOpen) closePanel(true); });
    // a tap or a click outside closes it; a finger that scrolls the page does not (the browser cancels that pointer)
    let down: { x: number; y: number } | null = null;
    on(document, "pointerdown", (e: PointerEvent) => { down = isOpen && !root.contains(e.target as Node) ? { x: e.clientX, y: e.clientY } : null; });
    on(document, "pointercancel", () => { down = null; });
    on(document, "pointerup", (e: PointerEvent) => {
      if (isOpen && down && Math.hypot(e.clientX - down.x, e.clientY - down.y) < 10) closePanel(false);
      down = null;
    });

    return () => {
      ac.abort();
      waiting?.kill();
      openTl?.kill();
      ctx.revert();
    };
  }, [s]);

  return (
    <div className="wf" ref={rootRef}>
      <section className="wf-panel" id="wf-panel" role="dialog" aria-modal="false" aria-labelledby="wf-title" hidden>
        <header className="wf-head">
          <span className="wf-av">
            <Image src="/logo.png" alt="" width={40} height={40} />
            <i aria-hidden="true" />
          </span>
          <div>
            <b id="wf-title">{s.team}</b>
            <small>{s.status}</small>
          </div>
          <button type="button" className="wf-x" aria-label={s.close}>
            <CloseGlyph />
          </button>
        </header>

        <div className="wf-body" data-lenis-prevent>
          <ol className="wf-chat">
            <li className="wf-msg">{s.hi}</li>
            <li className="wf-msg wf-shot">
              <span>{s.shot}</span>
              <Image src="/screens/invoices.webp" alt={s.shotAlt} width={1600} height={1000} sizes="300px" />
            </li>
            <li className="wf-msg">{s.ask}</li>
            <li className="wf-typing" aria-hidden="true" hidden><i /><i /><i /></li>
          </ol>

          <p className="wf-ql">{s.quick}</p>
          <ul className="wf-q">
            {s.replies.map((r) => (
              <li key={r.label}>
                <a href={wa(number, r.text)} target="_blank" rel="noopener noreferrer">
                  <span>{r.label}</span>
                  <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 12h14M13 6l6 6-6 6" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round" /></svg>
                </a>
              </li>
            ))}
          </ul>
        </div>

        <div className="wf-foot">
          <a className="wf-cta" href={wa(number, text)} target="_blank" rel="noopener noreferrer">
            <WaGlyph />
            <span>{s.cta}</span>
          </a>
          <small>{s.note}</small>
        </div>
      </section>

      <div className="wf-peek">
        {/* first in the box for the keyboard; the rest is a picture of a message, not read out */}
        <button type="button" className="wf-pk-x" aria-label={s.peekClose}><CloseGlyph /></button>
        <div className="wf-pk-h" aria-hidden="true">
          <span className="wf-pk-av"><WaGlyph /></span>
          <b>{s.peekName}</b>
        </div>
        <div className="wf-pk-typing" aria-hidden="true"><i /><i /><i /></div>
        <p className="wf-pk-msg" aria-hidden="true">{s.peekMsg}</p>
        <div className="wf-pk-card" aria-hidden="true">
          <svg viewBox="0 0 34 34"><rect x="6" y="3" width="22" height="28" fill="currentColor" opacity=".14" /><path d="M11 11h12M11 16h12M11 21h7" stroke="currentColor" strokeWidth="2" strokeLinecap="round" /></svg>
          <div>
            <small dir="ltr">{s.peekCard}</small>
            <span className="wf-pk-bar"><i /></span>
          </div>
        </div>
        <span className="wf-pk-cta" aria-hidden="true">{s.peekCta}</span>
      </div>

      <a className="wf-btn" href={wa(number, text)} target="_blank" rel="noopener noreferrer" aria-label={s.open}>
        <svg className="wf-ring" viewBox="0 0 72 72" aria-hidden="true">
          <rect className="wf-track" x="1" y="1" width="70" height="70" />
          <rect className="wf-prog" x="1" y="1" width="70" height="70" />
        </svg>
        <span className="wf-ic wf-ic-wa"><WaGlyph /></span>
        <span className="wf-ic wf-ic-x"><CloseGlyph /></span>
        <span className="wf-dot" aria-hidden="true">1</span>
      </a>
    </div>
  );
}

/** On every page but the course's: its form needs the room, the merchant's messages are not for a student, and it has WhatsApp links of its own. */
export function WhatsAppFab(props: { s: FabStrings; number: string; text: string }) {
  return usePathname().endsWith("/course") ? null : <Fab {...props} />;
}
