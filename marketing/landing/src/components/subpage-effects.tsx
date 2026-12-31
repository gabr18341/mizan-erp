"use client";

import { useEffect } from "react";
import gsap from "gsap";
import { ScrollTrigger } from "gsap/ScrollTrigger";
import Lenis from "lenis";

const $ = <T extends Element = HTMLElement>(s: string, r: ParentNode = document) => r.querySelector<T>(s);
const $$ = <T extends Element = HTMLElement>(s: string, r: ParentNode = document) => [...r.querySelectorAll<T>(s)];
const esc = (s: string) =>
  s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);

declare global {
  interface Window { __mzLoader?: number }
}

type Sub = "tour" | "about" | "contact" | "course";

/**
 * Motion of the pages under the home page (the tour, About and Contact), in the home page's language: Lenis smooth
 * scroll, the nav that hides and turns solid, the cursor ring and magnetic buttons, headings that rise word by word, the
 * hero entering once on load and each big picture opening once. Each page adds its own moment: the tour pins the till's
 * three steps beside one window; About settles its balance level and strikes its five problems through one by one;
 * the course page balances an entry and brings the certificate out from behind it;
 * Contact plays a short chat in its hero and fills a line through its four steps as the page scrolls.
 * The markup is complete without it; under reduced motion nothing moves and everything shows.
 */
export function SubpageEffects({ page }: { page: Sub }) {
  useEffect(() => {
    const ac = new AbortController();
    const on = (t: Window | Element, type: string, fn: (e: never) => void, o: AddEventListenerOptions = {}) =>
      t.addEventListener(type, fn as EventListener, { ...o, signal: ac.signal });
    const html = document.documentElement;
    // No intro loader on these pages: the hero itself enters.
    clearTimeout(window.__mzLoader);
    html.classList.add("ld-done");
    if (matchMedia("(prefers-reduced-motion: reduce)").matches) {
      html.classList.add("no-anim");
      return () => ac.abort();
    }

    gsap.registerPlugin(ScrollTrigger);
    const tickers: gsap.TickerCallback[] = [];
    const addTicker = (fn: gsap.TickerCallback) => { gsap.ticker.add(fn); tickers.push(fn); };

    const lenis = new Lenis({ lerp: 0.09, smoothWheel: true });
    lenis.on("scroll", ScrollTrigger.update);
    addTicker((t) => lenis.raf(t * 1000));
    gsap.ticker.lagSmoothing(0);
    $$<HTMLAnchorElement>('a[href^="#"]').forEach((a) =>
      on(a, "click", (e: MouseEvent) => {
        const id = a.getAttribute("href")!;
        const target = id.length > 1 ? $(id) : null;
        if (!target) return;
        e.preventDefault();
        lenis.scrollTo(target, { offset: 0, duration: 1.4 });
        target.focus({ preventScroll: true });
      }),
    );

    const ctx = gsap.context(() => {
      /* nav */
      const nav = $("#nav")!;
      let lastY = 0;
      lenis.on("scroll", ({ scroll }: Lenis) => {
        nav.classList.toggle("solid", scroll > 40);
        nav.classList.toggle("hide", scroll > lastY && scroll > 300);
        lastY = scroll;
      });

      /* cursor ring + magnetic buttons */
      if (matchMedia("(hover:hover)").matches) {
        const c = $(".cursor")!;
        const xTo = gsap.quickTo(c, "x", { duration: 0.45, ease: "power3" }), yTo = gsap.quickTo(c, "y", { duration: 0.45, ease: "power3" });
        on(window, "pointermove", (e: PointerEvent) => { c.classList.add("on"); xTo(e.clientX); yTo(e.clientY); }, { passive: true });
        $$("a,button,video").forEach((el) => {
          on(el, "pointerenter", () => c.classList.add("big"));
          on(el, "pointerleave", () => c.classList.remove("big"));
        });
        $$(".magnetic").forEach((el) => {
          const mx = gsap.quickTo(el, "x", { duration: 0.5, ease: "elastic.out(1,.4)" }), my = gsap.quickTo(el, "y", { duration: 0.5, ease: "elastic.out(1,.4)" });
          on(el, "pointermove", (e: PointerEvent) => {
            const r = el.getBoundingClientRect();
            mx((e.clientX - r.left - r.width / 2) * 0.25);
            my((e.clientY - r.top - r.height / 2) * 0.35);
          });
          on(el, "pointerleave", () => { mx(0); my(0); });
        });
      }

      /* headings split into words (the heading keeps its text as its accessible name) */
      const hidePct = html.lang === "ar" ? 165 : 115;
      const splits = new Map<Element, HTMLElement[]>();
      $$(".split").forEach((h) => {
        const text = h.dataset.text ?? h.textContent!.trim();
        h.dataset.text = text;
        h.setAttribute("aria-label", text);
        h.innerHTML = text.split(/\s+/).map((w) => `<span class="w" aria-hidden="true"><span>${esc(w)}</span></span>`).join(" ");
        splits.set(h, $$(".w>span", h));
      });

      /* hero: enters once on load */
      const heroWords = splits.get($("#h1")!)!;
      gsap.timeline({ defaults: { ease: "expo.out" } })
        .from(heroWords, { yPercent: hidePct, duration: 1.1, stagger: 0.06 }, 0.1)
        .from("[data-enter]", { opacity: 0, y: 26, duration: 1, stagger: 0.1, ease: "power3.out" }, 0.35)
        .add(page === "tour" ? tourHero() : page === "about" ? aboutHero() : page === "course" ? courseHero() : contactHero(), 0.45);

      /* other headings rise as they come in */
      $$(".split").forEach((h) => {
        if (h.id === "h1") return;
        const w = splits.get(h)!;
        gsap.set(w, { yPercent: hidePct });
        ScrollTrigger.create({ trigger: h, start: "top 85%", once: true, onEnter: () => gsap.to(w, { yPercent: 0, duration: 1, stagger: 0.06, ease: "expo.out" }) });
      });

      /* big windows open once from their middle */
      $$(".reveal").forEach((el) => {
        gsap.from(el, { clipPath: "inset(10% 14% 10% 14%)", y: 60, duration: 1.4, ease: "expo.out", scrollTrigger: { trigger: el, start: "top 85%", once: true } });
        const img = $("img", el);
        if (img) gsap.from(img, { scale: 1.15, duration: 1.8, ease: "expo.out", scrollTrigger: { trigger: el, start: "top 85%", once: true } });
      });

      const mm = gsap.matchMedia();
      if (page === "tour") tourMoments(mm);
      else if (page === "about") aboutMoments(mm, on);
      else if (page === "course") courseMoments();
      else contactMoments();
      return () => mm.revert();
    });

    // A link to a section (mizan-erp-sd.com/#survey) lands on it: the browser's own jump happens before the pinned
    // scenes add their scroll length, so the page is moved again after each refresh, until the visitor scrolls.
    let moved = false;
    const stop = () => { moved = true; };
    ["wheel", "touchstart", "keydown", "pointerdown"].forEach((t) => on(window, t, stop, { passive: true, once: true }));
    const toHash = () => {
      const id = decodeURIComponent(location.hash.slice(1));
      const target = id ? document.getElementById(id) : null;
      if (!moved && target) {
        lenis.resize(); // its cached page length predates the pin spacers; scrollTo clamps to it
        lenis.scrollTo(target, { offset: -10, immediate: true, force: true });
      }
    };
    const refresh = () => { ScrollTrigger.refresh(); toHash(); };
    if (document.readyState === "complete") requestAnimationFrame(refresh);
    else on(window, "load", refresh);
    document.fonts?.ready.then(() => { if (!ac.signal.aborted) refresh(); });

    return () => {
      ac.abort();
      ctx.revert();
      tickers.forEach((fn) => gsap.ticker.remove(fn));
      lenis.destroy();
    };
  }, [page]);

  return null;
}

/* ---------- tour ---------- */

/** The tour's hero: the dashboard window rises and opens from its middle. */
function tourHero() {
  return gsap.timeline({ defaults: { ease: "expo.out" } })
    .from(".t-hero-shot", { y: 140, clipPath: "inset(18% 10% 0% 10%)", duration: 1.5 }, 0)
    .from(".t-hero-shot img", { scale: 1.12, duration: 1.8 }, 0);
}

/** The till: three steps pinned beside one window, on wide screens. */
function tourMoments(mm: gsap.MatchMedia) {
  mm.add("(min-width: 901px)", () => {
    const steps = $$(".t-step"), layers = $$(".t-layer"), bar = $(".t-progress>span")!;
    let cur = -1;
    const show = (i: number) => {
      if (i === cur) return;
      cur = i;
      steps.forEach((s, k) => s.classList.toggle("on", k === i));
      layers.forEach((l, k) => {
        l.classList.toggle("on", k === i);
        if (k === i) l.removeAttribute("aria-hidden"); else l.setAttribute("aria-hidden", "true");
      });
    };
    show(0);
    ScrollTrigger.create({
      trigger: ".t-pos-pin",
      start: "top top",
      end: "+=220%",
      pin: true,
      scrub: true,
      onUpdate: (st) => {
        gsap.set(bar, { scaleY: st.progress });
        show(Math.min(steps.length - 1, Math.floor(st.progress * steps.length * 0.999)));
      },
    });
    return () => show(0);
  });
}

/* ---------- About ---------- */

// Must match the geometry in about-art.tsx (ScaleArt).
const PIVOT = { x: 300, y: 96 }, ARM = 205;

/** Tilts the balance: the beam turns round the pivot and each pan follows its end, staying upright. */
function tilt(deg: number) {
  const r = (deg * Math.PI) / 180, dx = ARM - ARM * Math.cos(r), dy = ARM * Math.sin(r);
  gsap.set(".a-scale .beam", { rotation: deg, svgOrigin: `${PIVOT.x} ${PIVOT.y}` });
  gsap.set(".a-scale .pan-l", { x: dx, y: -dy });
  gsap.set(".a-scale .pan-r", { x: -dx, y: dy });
}

/** About's hero: the balance comes in tipped toward the shop's side, the ledger drops in, and the beam settles level. */
function aboutHero() {
  const beam = { deg: -13 };
  tilt(beam.deg);
  gsap.set(".a-scale .level", { opacity: 0, scale: 0.4, svgOrigin: `${PIVOT.x} ${PIVOT.y - 61}` });
  return gsap.timeline()
    .from(".a-hero-art", { opacity: 0, y: 60, duration: 1.2, ease: "expo.out" }, 0)
    .from(".a-scale .pan-l .tile", { y: -120, opacity: 0, duration: 0.8, stagger: 0.12, ease: "back.out(1.6)" }, 0.2)
    .from(".a-scale .pan-r .tile", { y: -160, opacity: 0, duration: 0.9, ease: "back.out(1.4)" }, 0.75)
    .to(beam, { deg: 0, duration: 1.8, ease: "elastic.out(1,.32)", onUpdate: () => tilt(beam.deg) }, 0.95)
    .to(".a-scale .level", { opacity: 1, scale: 1, duration: 0.6, ease: "back.out(2)" }, 1.9);
}

type On = (t: Window | Element, type: string, fn: (e: never) => void, o?: AddEventListenerOptions) => void;

function aboutMoments(mm: gsap.MatchMedia, on: On) {
  /* the balance leans a little toward the pointer, then comes back level */
  const art = $(".a-hero-art");
  if (art && matchMedia("(hover:hover)").matches) {
    const lean = { deg: 0 };
    const to = (deg: number) => gsap.to(lean, { deg, duration: 1.2, ease: "elastic.out(1,.4)", overwrite: true, onUpdate: () => tilt(lean.deg) });
    on(art, "pointermove", (e: PointerEvent) => {
      const r = art.getBoundingClientRect();
      to(((e.clientX - r.left) / r.width - 0.5) * 8);
    });
    on(art, "pointerleave", () => to(0));
  }

  /* one ledger: the book appears, the lines draw in toward it, then the modules arrive one by one */
  gsap.set(".hub-line", { strokeDashoffset: 1 });
  gsap.set(".hub-center", { scale: 0.6, opacity: 0 });
  gsap.set(".hub-node", { scale: 0.5, opacity: 0 });
  ScrollTrigger.create({
    trigger: ".a-hub",
    start: "top 75%",
    once: true,
    onEnter: () => {
      gsap.timeline()
        .to(".hub-center", { scale: 1, opacity: 1, duration: 0.9, ease: "back.out(1.8)" })
        .to(".hub-line", { strokeDashoffset: 0, duration: 1, stagger: 0.08, ease: "power2.inOut" }, 0.2)
        .to(".hub-node", { scale: 1, opacity: 1, duration: 0.7, stagger: 0.08, ease: "back.out(1.8)" }, 0.35)
        .add(() => $(".a-hub")?.classList.add("live"));
    },
  });

  /* how we work, the facts, the contact card: each comes in once */
  const once = (trigger: string, fn: () => void, start = "top 80%") => ScrollTrigger.create({ trigger, start, once: true, onEnter: fn });
  gsap.set(".a-card", { y: 60, opacity: 0 });
  once(".a-cards", () => gsap.to(".a-card", { y: 0, opacity: 1, duration: 1, stagger: 0.1, ease: "expo.out" }));
  gsap.set(".a-dl>div", { y: 24, opacity: 0 });
  once(".a-dl", () => gsap.to(".a-dl>div", { y: 0, opacity: 1, duration: 0.8, stagger: 0.06, ease: "power3.out" }));
  gsap.set(".a-contact", { clipPath: "inset(12% 12% 12% 12%)", y: 50 });
  once(".a-contact", () => gsap.to(".a-contact", { clipPath: "inset(0% 0% 0% 0%)", y: 0, duration: 1.3, ease: "expo.out" }), "top 88%");

  /* why: each problem is struck through, then its answer arrives */
  const dir = document.dir === "rtl" ? -1 : 1;
  const rowTl = (row: HTMLElement) =>
    gsap.timeline()
      .fromTo(row, { "--on": 0 }, { "--on": 1, duration: 0.4 }, 0)
      .fromTo($(".a-strike", row), { "--strike": 0 }, { "--strike": 1, duration: 1, ease: "power2.inOut" }, 0.1)
      .fromTo($(".a-prob", row), { opacity: 1 }, { opacity: 0.5, duration: 0.6 }, 0.6)
      .fromTo($(".a-row-arrow", row), { opacity: 0, x: -16 * dir }, { opacity: 1, x: 0, duration: 0.7, ease: "power3.out" }, 0.6)
      .fromTo($(".a-ans", row), { opacity: 0, x: -30 * dir }, { opacity: 1, x: 0, duration: 0.9, ease: "power3.out" }, 0.7);
  const rows = $$(".a-row");
  mm.add("(min-width: 901px)", () => {
    const tl = gsap.timeline({ scrollTrigger: { trigger: ".a-why-pin", start: "top top", end: "+=260%", pin: true, scrub: 0.6 } });
    rows.forEach((row, i) => tl.add(rowTl(row), i * 1.1));
    tl.to({}, { duration: 0.6 });
  });
  mm.add("(max-width: 900px)", () => {
    rows.forEach((row) => {
      const tl = rowTl(row).pause();
      ScrollTrigger.create({ trigger: row, start: "top 78%", once: true, onEnter: () => tl.play() });
    });
  });
}

/* ---------- Contact ---------- */

/** Contact's hero: the chat rises, the merchant asks, the team types and answers, and the reply is read. */
function contactHero() {
  const pop = { opacity: 0, y: 18, scale: 0.94, duration: 0.6, ease: "back.out(1.8)" };
  gsap.set(".c-typing", { opacity: 0 });
  return gsap.timeline()
    .from(".c-hero-art", { opacity: 0, y: 60, duration: 1.2, ease: "expo.out" }, 0)
    .from(".c-b1", pop, 0.6)
    .to(".c-typing", { opacity: 1, duration: 0.3 }, 1.2)
    .to(".c-typing", { opacity: 0, duration: 0.2 }, 2.4)
    .from(".c-b2", pop, 2.45)
    .from(".c-b3", pop, 3.2)
    .fromTo(".c-ticks", { color: "rgba(234,220,200,.5)" }, { color: "#F3C9A6", duration: 0.4 }, 3.9);
}

function contactMoments() {
  const once = (trigger: string, fn: () => void, start = "top 80%") => ScrollTrigger.create({ trigger, start, once: true, onEnter: fn });

  /* the composer: the fields come in one by one, the preview opens beside them */
  gsap.set(".c-form>*", { y: 26, opacity: 0 });
  gsap.set(".c-preview", { clipPath: "inset(10% 10% 10% 10%)", y: 50 });
  once(".c-compose", () => {
    gsap.to(".c-form>*", { y: 0, opacity: 1, duration: 0.8, stagger: 0.07, ease: "power3.out" });
    gsap.to(".c-preview", { clipPath: "inset(0% 0% 0% 0%)", y: 0, duration: 1.3, ease: "expo.out", delay: 0.15 });
  });

  /* the channels */
  gsap.set(".c-card", { y: 60, opacity: 0 });
  once(".c-cards", () => gsap.to(".c-card", { y: 0, opacity: 1, duration: 1, stagger: 0.1, ease: "expo.out" }));

  stepsLine();
}

/** Four steps on a line (Contact, the course): it fills with the scroll and each step lights as the line reaches it. */
function stepsLine() {
  const track = $(".c-track");
  const steps = $$(".c-step");
  if (!track) return;
  ScrollTrigger.create({
    trigger: track,
    start: "top 85%",
    end: "top 25%",
    scrub: 0.4,
    onUpdate: (st) => {
      track.style.setProperty("--p", st.progress.toFixed(3));
      steps.forEach((s, i) => s.classList.toggle("on", st.progress >= (i / (steps.length - 1)) * 0.96));
    },
  });
}

/* ---------- the ERP course ---------- */

/** The course's hero: the entry comes in line by line and balances, then the certificate slides out from behind it. */
function courseHero() {
  const dir = document.dir === "rtl" ? -1 : 1;
  return gsap.timeline()
    .from(".co-entry", { opacity: 0, y: 60, duration: 1.1, ease: "expo.out" }, 0)
    .from(".co-line", { opacity: 0, x: -24 * dir, duration: 0.6, stagger: 0.25, ease: "power3.out" }, 0.45)
    .from(".co-total", { opacity: 0, duration: 0.5 }, 1.1)
    .from(".co-ok", { opacity: 0, scale: 0.9, duration: 0.5, ease: "back.out(2)" }, 1.4)
    .from(".co-cert", { y: 90, rotation: 0, opacity: 0, duration: 1.2, ease: "expo.out" }, 1.55);
}

function courseMoments() {
  gsap.set(".co-topics>li", { y: 40, opacity: 0 });
  ScrollTrigger.create({ trigger: ".co-topics", start: "top 80%", once: true, onEnter: () => gsap.to(".co-topics>li", { y: 0, opacity: 1, duration: 0.9, stagger: 0.07, ease: "expo.out" }) });
  stepsLine();
}
