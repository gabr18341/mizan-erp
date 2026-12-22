"use client";

import { useEffect } from "react";
import gsap from "gsap";
import { ScrollTrigger } from "gsap/ScrollTrigger";
import { DrawSVGPlugin } from "gsap/DrawSVGPlugin";
import Lenis from "lenis";
import { END_RATE, RATE_ITEMS, SHIFT_BASE, SHIFT_STEPS, START_RATE, fmt, round50 } from "@/lib/demo";

export type EffectStrings = {
  online: string;
  offline: string;
  synced: string;
  pending: string;
  uploaded: string;
  billedY: string;
  debit: [string, string];
  credit: [string, string];
};

const $ = <T extends Element = HTMLElement>(s: string, r: ParentNode = document) => r.querySelector<T>(s);
const $$ = <T extends Element = HTMLElement>(s: string, r: ParentNode = document) => [...r.querySelectorAll<T>(s)];
const esc = (s: string) =>
  s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]!);

declare global {
  interface Window { __mzLoader?: number }
}

/* Beam geometry of the hero scale (SVG units). */
const L = 220, CX = 280, CY = 119;

/**
 * Motion and the few interactive bits of the page. The markup is complete without it:
 * this only animates, and runs the pricing toggle.
 */
export function LandingEffects({ s }: { s: EffectStrings }) {
  useEffect(() => {
    const ac = new AbortController();
    const on = (t: Window | Element, type: string, fn: (e: never) => void, o: AddEventListenerOptions = {}) =>
      t.addEventListener(type, fn as EventListener, { ...o, signal: ac.signal });
    const reduce = matchMedia("(prefers-reduced-motion: reduce)").matches;
    const cleanups: (() => void)[] = [];

    /* ===== pricing toggle ===== */
    let bill: "m" | "y" = "m";
    const setBill = (b: "m" | "y") => {
      bill = b;
      $$("button[data-bill]").forEach((btn) => btn.setAttribute("aria-pressed", String(btn.dataset.bill === b)));
      const active = $(`.toggle button[data-bill="${b}"]`), knob = $("#knob");
      if (active && knob && active.parentElement) {
        const box = active.parentElement.getBoundingClientRect(), r = active.getBoundingClientRect();
        knob.style.left = `${r.left - box.left}px`;
        knob.style.width = `${r.width}px`;
        active.parentElement.classList.add("ready");
      }
      $$(".price strong").forEach((el) => {
        const v = Number(el.dataset[b]);
        if (!reduce) {
          const o = { v: Number(el.textContent?.replace(/\D/g, "")) };
          gsap.to(o, { v, duration: 0.6, ease: "power2.out", onUpdate: () => { el.textContent = `$${Math.round(o.v)}`; } });
        } else el.textContent = `$${v}`;
      });
      $$("[data-monthly]").forEach((p) => {
        p.textContent = b === "y" ? s.billedY + Number(p.dataset.monthly) * 10 : "";
      });
    };
    $$("button[data-bill]").forEach((btn) => on(btn, "click", () => setBill(btn.dataset.bill as "m" | "y")));
    const raf = requestAnimationFrame(() => setBill("m"));
    cleanups.push(() => cancelAnimationFrame(raf));
    on(window, "resize", () => setBill(bill));

    /* ===== motion ===== */
    // The loader is hidden through a class, never removed: React owns that node.
    const html = document.documentElement;
    const killLoader = () => html.classList.add("ld-done");
    // Too late for an intro (the failsafe already showed the page, or it is about to): show the hero as it
    // is and only animate the scale. Otherwise this script takes the loader over from the boot timer.
    const late = html.classList.contains("ld-done") || performance.now() > 1500;
    clearTimeout(window.__mzLoader);
    if (late) killLoader();
    const loaderTimer = setTimeout(killLoader, 3500);
    cleanups.push(() => clearTimeout(loaderTimer));

    if (reduce) {
      killLoader();
      html.classList.add("no-anim");
      $("#panL")?.setAttribute("transform", `translate(${CX - L} ${CY})`);
      $("#panR")?.setAttribute("transform", `translate(${CX + L} ${CY})`);
      $("#ok")?.setAttribute("opacity", "1");
      return () => { ac.abort(); cleanups.forEach((f) => f()); };
    }

    gsap.registerPlugin(ScrollTrigger, DrawSVGPlugin);
    const rtl = html.dir === "rtl";
    const sign = rtl ? 1 : -1;
    const created: Element[] = [];
    const tickers: gsap.TickerCallback[] = [];
    const addTicker = (fn: gsap.TickerCallback) => { gsap.ticker.add(fn); tickers.push(fn); };

    /* smooth scroll */
    const lenis = new Lenis({ lerp: 0.09, smoothWheel: true });
    lenis.on("scroll", ScrollTrigger.update);
    addTicker((t) => lenis.raf(t * 1000));
    gsap.ticker.lagSmoothing(0);
    $$<HTMLAnchorElement>('a[href^="#"]').forEach((a) =>
      on(a, "click", (e: MouseEvent) => {
        const id = a.getAttribute("href")!;
        if (id.length < 2) return;
        const target = $(id);
        if (!target) return;
        e.preventDefault();
        lenis.scrollTo(target, { offset: id === "#top" ? 0 : -10, duration: 1.4 });
        target.focus({ preventScroll: true });
      }),
    );

    const ctx = gsap.context(() => {
      /* nav hide/show */
      const nav = $("#nav")!;
      let lastY = 0;
      lenis.on("scroll", ({ scroll }: Lenis) => {
        nav.classList.toggle("solid", scroll > 40);
        nav.classList.toggle("hide", scroll > lastY && scroll > 300);
        lastY = scroll;
      });

      /* cursor ring + magnetic */
      if (matchMedia("(hover:hover)").matches) {
        const c = $(".cursor")!;
        const xTo = gsap.quickTo(c, "x", { duration: 0.45, ease: "power3" }), yTo = gsap.quickTo(c, "y", { duration: 0.45, ease: "power3" });
        on(window, "pointermove", (e: PointerEvent) => { c.classList.add("on"); xTo(e.clientX); yTo(e.clientY); }, { passive: true });
        $$("a,button,summary").forEach((el) => {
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

      /* split headings into words (the heading keeps its text as its accessible name) */
      // Arabic word masks are taller (globals.css, html[lang=ar] .w), so words start further down to stay hidden.
      // Start offset for the word reveal, in % of the word's own height (L em).
      // A word is hidden once it travels L + the .w mask's block padding:
      // ar: L 1.22-1.3 + .16em + .46em in globals.css => >=151%; en: .06em x2 => ~112%.
      // Keep in step with the html[lang=ar] heading line-heights and .w padding.
      const hidePct = document.documentElement.lang === "ar" ? 165 : 115;
      const splits = new Map<Element, HTMLElement[]>();
      $$(".split").forEach((h) => {
        const text = h.dataset.text ?? h.textContent!.trim();
        h.dataset.text = text;
        h.setAttribute("aria-label", text);
        h.innerHTML = text.split(/\s+/).map((w) => `<span class="w" aria-hidden="true"><span>${esc(w)}</span></span>`).join(" ");
        splits.set(h, $$(".w>span", h));
      });

      /* ===== hero balance ===== */
      const beam = $("#beam")!, panL = $("#panL")!, panR = $("#panR")!;
      const st = { a: late ? 0 : -16 };
      const setBeam = () => {
        const rad = (st.a * Math.PI) / 180, dx = L * Math.cos(rad), dy = L * Math.sin(rad);
        beam.setAttribute("transform", `rotate(${st.a} ${CX} ${CY})`);
        panL.setAttribute("transform", `translate(${CX - dx} ${CY - dy})`);
        panR.setAttribute("transform", `translate(${CX + dx} ${CY + dy})`);
      };
      setBeam();
      // Debit sits on the reading-start side: right in Arabic, left in English.
      const chipsL = rtl ? s.credit : s.debit, chipsR = rtl ? s.debit : s.credit;
      const NS = "http://www.w3.org/2000/svg";
      const mkChip = (txt: string, y: number, gold: boolean) => {
        const g = document.createElementNS(NS, "g");
        const r = document.createElementNS(NS, "rect");
        Object.entries({ x: -78, y, width: 156, height: 34, rx: 0, fill: gold ? "#C6601F" : "#EADCC8" }).forEach(([k, v]) => r.setAttribute(k, String(v)));
        const t = document.createElementNS(NS, "text");
        Object.entries({ x: 0, y: y + 23, "text-anchor": "middle", "font-size": 15, "font-weight": 500, fill: "#0A0F14", direction: rtl ? "rtl" : "ltr" }).forEach(([k, v]) => t.setAttribute(k, String(v)));
        t.textContent = txt;
        g.append(r, t);
        created.push(g);
        return g;
      };
      const cl = [mkChip(chipsL[0], 106, true), mkChip(chipsL[1], 70, false)];
      const cr = [mkChip(chipsR[0], 106, true), mkChip(chipsR[1], 70, false)];
      $("#loadL")!.append(...cl);
      $("#loadR")!.append(...cr);
      gsap.set([...cl, ...cr], { y: -420, opacity: 0 });

      const intro = gsap.timeline({ defaults: { ease: "power3.out" } });
      if (!late) {
        // Hide the hero text only when it has not been seen yet, then reveal it after the loader wipe.
        const heroWords = splits.get($("#h1")!)!;
        gsap.set(heroWords, { yPercent: hidePct });
        gsap.set(".hero .fade", { opacity: 0, y: 24 });
        const loader = $(".loader")!, p = $<SVGPathElement>(".ld")!, len = p.getTotalLength();
        gsap.set(p, { strokeDasharray: len, strokeDashoffset: len });
        intro
          .to(p, { strokeDashoffset: 0, duration: 0.9, ease: "power2.inOut" })
          .to(loader, { clipPath: "inset(0 0 100% 0)", duration: 0.8, ease: "expo.inOut", onComplete: killLoader }, "+=.1")
          .to(heroWords, { yPercent: 0, duration: 1.1, stagger: 0.07, ease: "expo.out" }, "-=.35")
          .to(".hero .fade", { opacity: 1, y: 0, duration: 0.9, stagger: 0.1 }, "-=.7");
      }
      // Where the scale stands under the text (phones, globals.css 900px) the weights wait until both pans can be seen:
      // the opening is over, they are on the screen, and the WhatsApp panel is not in front of them. Beside the text it is part
      // of the opening.
      const stacked = matchMedia("(max-width:900px)").matches;
      const weigh = stacked ? gsap.timeline({ paused: true, defaults: { ease: "power3.out" } }) : intro;
      if (stacked) {
        const scale = $(".scale")!;
        let tick = 0;
        scale.dataset.weighing = ""; // the WhatsApp panel does not open by itself over it until it has settled
        const wait = () => {
          if (tick++ % 6 || intro.isActive()) return;
          const r = scale.getBoundingClientRect(), chat = $(".wf-open .wf-panel");
          const floor = chat ? chat.getBoundingClientRect().top : innerHeight * 0.94;
          if (r.top + r.height * 0.1 < 0 || r.top + r.height * 0.66 > floor) return;
          gsap.ticker.remove(wait);
          weigh.play();
        };
        addTicker(wait);
      }
      weigh
        .to(cl[0], { y: 0, opacity: 1, duration: 0.55, ease: "bounce.out" }, stacked ? 0 : late ? 0.2 : "-=1")
        .to(st, { a: -22, duration: 0.35, onUpdate: setBeam }, "<.3")
        .to(cr[0], { y: 0, opacity: 1, duration: 0.55, ease: "bounce.out" }, "<.1")
        .to(st, { a: 0, duration: 0.9, ease: "elastic.out(1,.35)", onUpdate: setBeam }, "<.3")
        .to(cr[1], { y: 0, opacity: 1, duration: 0.55, ease: "bounce.out" }, "<.25")
        .to(st, { a: 14, duration: 0.35, onUpdate: setBeam }, "<.3")
        .to(cl[1], { y: 0, opacity: 1, duration: 0.55, ease: "bounce.out" }, "<.1")
        .to(st, { a: 0, duration: 1.2, ease: "elastic.out(1,.3)", onUpdate: setBeam }, "<.3")
        .to("#ok", { opacity: 1, duration: 0.4 }, "-=.8")
        .fromTo("#ok", { scale: 0.4, svgOrigin: "280 58" }, { scale: 1, duration: 0.8, ease: "back.out(2.5)" }, "<")
        .call(() => { delete $(".scale")!.dataset.weighing; }, [], "-=0.4");

      // idle sway following the pointer
      weigh.eventCallback("onComplete", () => {
        const sway = gsap.quickTo(st, "a", { duration: 1.2, ease: "power3", onUpdate: setBeam });
        on(window, "pointermove", (e: PointerEvent) => sway((e.clientX / innerWidth - 0.5) * 6), { passive: true });
      });
      gsap.to("#scale", { yPercent: 14, scale: 0.92, ease: "none", scrollTrigger: { trigger: ".hero", start: "top top", end: "bottom top", scrub: true } });
      gsap.to(".hero h1", { yPercent: -18, opacity: 0.2, ease: "none", scrollTrigger: { trigger: ".hero", start: "top top", end: "bottom top", scrub: true } });

      /* ===== marquee driven by scroll velocity ===== */
      const m1 = $("#mq1")!, m2 = $("#mq2")!;
      let p1 = 0, p2 = 0, dir = 1;
      lenis.on("scroll", ({ direction }: Lenis) => { if (direction) dir = direction; });
      addTicker(() => {
        const v = 0.6 + Math.min(Math.abs(lenis.velocity) * 0.18, 8);
        const w1 = m1.scrollWidth / 3, w2 = m2.scrollWidth / 3;
        p1 = (p1 + v * dir) % w1;
        p2 = (p2 - v * dir) % w2;
        m1.style.transform = `translateX(${-sign * (p1 > 0 ? p1 - w1 : p1)}px)`;
        m2.style.transform = `translateX(${-sign * (p2 > 0 ? p2 - w2 : p2)}px)`;
      });

      /* ===== headings reveal ===== */
      $$(".split").forEach((h) => {
        if (h.id === "h1") return;
        const w = splits.get(h)!;
        gsap.set(w, { yPercent: hidePct });
        ScrollTrigger.create({ trigger: h, start: "top 85%", once: true, onEnter: () => gsap.to(w, { yPercent: 0, duration: 1, stagger: 0.06, ease: "expo.out" }) });
      });
      $$(".lead, .note, .pnote").forEach((el) => {
        if (el.closest(".hero")) return;
        gsap.from(el, { opacity: 0, y: 30, duration: 1, ease: "power3.out", scrollTrigger: { trigger: el, start: "top 88%", once: true } });
      });

      /* ===== statement scrub ===== */
      const stEl = $("#statement")!;
      const stText = stEl.dataset.text ?? stEl.textContent!.trim();
      stEl.dataset.text = stText;
      // Plain spans, not aria-hidden: a paragraph cannot carry an accessible name, so the words are the text.
      stEl.innerHTML = stText.split(/\s+/).map((w) => `<span class="sw">${esc(w)}</span>`).join(" ");
      gsap.to("#statement .sw", { opacity: 1, stagger: 0.5, ease: "none", scrollTrigger: { trigger: stEl, start: "top 75%", end: "bottom 45%", scrub: true } });

      const mm = gsap.matchMedia();
      // A pinned scene holds while its animation plays. When its content is taller than the screen (phones: the text
      // stacks above the picture), pin at its bottom so the animated picture is what stays in view, not the heading.
      const pinStart = (pinEl: HTMLElement) => () => (pinEl.offsetHeight > innerHeight ? "bottom bottom" : "top top");

      /* ===== modules horizontal (every width: on phones too the cards slide as the page scrolls) ===== */
      const track = $("#track")!;
      const dist = () => Math.max(0, track.scrollWidth - innerWidth);
      gsap.to(track, {
        x: () => sign * dist(), ease: "none",
        scrollTrigger: {
          trigger: ".mods", pin: ".mods-pin", start: pinStart($(".mods-pin")!), end: () => "+=" + dist() * (innerWidth > 900 ? 1 : 1.4), scrub: 1, invalidateOnRefresh: true,
          onUpdate: (self) => gsap.set("#modsBar", { scaleX: self.progress }),
        },
      });
      gsap.from(".card .ill svg > *", { opacity: 0, stagger: 0.02, duration: 0.6, ease: "power2.out", scrollTrigger: { trigger: ".mods", start: "top 60%", once: true } });
      mm.add("(min-width: 901px)", () => {
        const skew = gsap.quickTo(track, "skewX", { duration: 0.5, ease: "power3" });
        const onScroll = () => skew(gsap.utils.clamp(-6, 6, lenis.velocity * -0.25 * sign));
        lenis.on("scroll", onScroll);
        return () => { lenis.off("scroll", onScroll); gsap.set(track, { clearProps: "skewX" }); };
      });
      // small looping life in module illustrations
      gsap.to(".ill .scan", { x: 10, repeat: -1, yoyo: true, duration: 1.4, ease: "sine.inOut" });
      gsap.to(".ill .pop", { y: -6, repeat: -1, yoyo: true, duration: 1.6, ease: "sine.inOut" });
      gsap.to(".ill .coin", { rotate: 18, svgOrigin: "252 62", repeat: -1, yoyo: true, duration: 1.2, ease: "sine.inOut" });
      gsap.to(".ill .truck", { x: sign * -10, repeat: -1, yoyo: true, duration: 1.8, ease: "sine.inOut" });
      gsap.to(".ill .eq", { scale: 1.12, svgOrigin: "160 150", repeat: -1, yoyo: true, duration: 1, ease: "sine.inOut" });
      gsap.to(".ill .tagx", { rotate: -6, svgOrigin: "246 24", repeat: -1, yoyo: true, duration: 1.5, ease: "sine.inOut" });
      gsap.from(".ill .days circle", { scale: 0, transformOrigin: "center", stagger: { each: 0.08, repeat: -1, repeatDelay: 2 }, duration: 0.4 });

      /* ===== offline scene ===== */
      const phone = $("#phone")!, steps = $$("#offSteps li"), tks = $$("#queue .tk"), pill = $("#pillTxt")!, qTxt = $("#qTxt")!, total = $("#phTotal")!;
      gsap.set(tks, { opacity: 0, x: sign * 30 });
      const setStep = (i: number) => steps.forEach((li, k) => li.classList.toggle("on", k <= i));
      gsap
        .timeline({
          scrollTrigger: {
            trigger: "#offline", pin: "#offline .scene-pin", start: pinStart($("#offline .scene-pin")!), end: () => "+=" + (innerWidth > 900 ? 1600 : 1200), scrub: 1, invalidateOnRefresh: true,
            onUpdate: (self) => {
              const p = self.progress;
              const isOff = p > 0.18 && p < 0.72;
              phone.classList.toggle("off", isOff);
              pill.textContent = isOff ? s.offline : s.online;
              setStep(p < 0.18 ? 0 : p < 0.72 ? 1 : 2);
              const n = Math.max(0, Math.min(5, Math.round(((p - 0.2) / 0.45) * 5)));
              if (p < 0.2) qTxt.textContent = s.synced;
              else if (p < 0.72) qTxt.textContent = `${n} ${s.pending}`;
              else qTxt.textContent = `5 ${s.uploaded}`;
              total.textContent = fmt(SHIFT_BASE + SHIFT_STEPS[n]);
            },
          },
        })
        .to({}, { duration: 0.2 })
        .to(tks, { opacity: 1, x: 0, stagger: 0.09, duration: 0.08 })
        .to({}, { duration: 0.1 })
        .to(tks, { opacity: 0, y: -120, stagger: 0.04, duration: 0.12, ease: "power2.in" })
        .to({}, { duration: 0.1 });
      gsap.from(phone, { y: 80, opacity: 0, duration: 1.2, ease: "power3.out", scrollTrigger: { trigger: phone, start: "top 90%", once: true } });

      /* ===== rate scene ===== */
      const rateNum = $("#rateNum")!, sdgs = RATE_ITEMS.map((_, i) => $(`#sdg${i}`)!);
      const rate = { r: START_RATE };
      gsap
        .timeline({ scrollTrigger: { trigger: ".rate", pin: ".rate .scene-pin", start: pinStart($(".rate .scene-pin")!), end: "+=1100", scrub: 1, invalidateOnRefresh: true } })
        .to(rate, {
          r: END_RATE, ease: "none", duration: 1,
          onUpdate: () => {
            rateNum.textContent = fmt(rate.r);
            RATE_ITEMS.forEach((it, i) => { sdgs[i].textContent = fmt(round50(it.usd * rate.r)); });
          },
        })
        .to("#board", { scale: 1.02, duration: 0.2, yoyo: true, repeat: 1 }, 0.4);
      gsap.from("#board", { y: 80, opacity: 0, duration: 1.2, ease: "power3.out", scrollTrigger: { trigger: "#board", start: "top 90%", once: true } });

      /* ===== whatsapp chat: the scene holds while the conversation plays, driven by the scroll ===== */
      const bubbles = ["#b1", "#b2", "#b3"], typers = ["#typing", "#typing2"];
      gsap.set(bubbles, { opacity: 0, y: 20, scale: 0.96 });
      gsap.set(typers, { opacity: 0, display: "none" });
      const chatTl = gsap
        .timeline({ paused: true })
        .set(bubbles, { opacity: 0, y: 20, scale: 0.96 })
        .set(typers, { opacity: 0, display: "none" })
        .to("#b1", { opacity: 1, y: 0, scale: 1, duration: 0.6, ease: "back.out(1.6)" }, 0.2)
        .set("#typing", { display: "inline-flex" }, "+=.4").to("#typing", { opacity: 1, duration: 0.25 })
        .set("#typing", { display: "none", opacity: 0 }, "+=1.1")
        .to("#b2", { opacity: 1, y: 0, scale: 1, duration: 0.6, ease: "back.out(1.6)" })
        .set("#typing2", { display: "inline-flex" }, "+=.5").to("#typing2", { opacity: 1, duration: 0.25 })
        .set("#typing2", { display: "none", opacity: 0 }, "+=1.3")
        .to("#b3", { opacity: 1, y: 0, scale: 1, duration: 0.6, ease: "back.out(1.6)" });
      const waPin = $(".wa-pin")!;
      ScrollTrigger.create({
        trigger: ".wa", pin: waPin, animation: chatTl, scrub: 1, invalidateOnRefresh: true,
        start: () => (waPin.offsetHeight > innerHeight ? "bottom bottom" : "top top"), end: "+=1400",
      });

      /* ===== people stack ===== */
      // the cards stack on every width (globals.css: sticky, top 110px; 76px on phones)
      const cards = $$(".pcard");
      cards.forEach((c, i) => {
        if (i === cards.length - 1) return;
        gsap.to(c, { scale: 0.92 - (cards.length - i) * 0.01, "--dim": 0.45, ease: "none", scrollTrigger: { trigger: cards[i + 1], start: "top bottom", end: () => `top ${parseFloat(getComputedStyle(cards[i + 1]).top) || 110}px`, scrub: true, invalidateOnRefresh: true } });
      });
      gsap.from(".pcard .bars rect", { scaleY: 0, transformOrigin: "bottom", stagger: 0.1, duration: 0.8, ease: "power3.out", scrollTrigger: { trigger: ".pcard .bars", start: "top 80%", once: true } });
      gsap.from(".pcard .pin circle", { scale: 0, transformOrigin: "center", stagger: 0.12, duration: 0.4, ease: "back.out(3)", scrollTrigger: { trigger: ".pcard .pin", start: "top 80%", once: true } });
      gsap.set(".pcard .ledger path", { strokeDasharray: 400 });
      gsap.fromTo(".pcard .ledger path", { strokeDashoffset: 400 }, { strokeDashoffset: 0, duration: 1.4, ease: "power2.out", scrollTrigger: { trigger: ".pcard .ledger", start: "top 80%", once: true } });
      $$(".pcard .ill2").forEach((el) =>
        gsap.fromTo(el, { clipPath: "inset(18% 18% 18% 18%)" }, { clipPath: "inset(0% 0% 0% 0%)", duration: 1.3, ease: "expo.out", scrollTrigger: { trigger: el, start: "top 85%", once: true } }),
      );

      /* ===== pricing & faq ===== */
      gsap.from(".plan", { y: 70, opacity: 0, stagger: 0.12, duration: 1, ease: "power3.out", scrollTrigger: { trigger: "#plans", start: "top 80%", once: true } });
      gsap.from("details", { y: 30, opacity: 0, stagger: 0.07, duration: 0.8, ease: "power3.out", scrollTrigger: { trigger: ".faq", start: "top 70%", once: true } });

      /* ===== survey: the heading rises, the timer ring draws round the disc, then each card is filled in ===== */
      if ($(".sv")) {
        const svWords = $$(".sv h2 .w>span");
        gsap.set(svWords, { yPercent: hidePct });
        ScrollTrigger.create({ trigger: ".sv h2", start: "top 85%", once: true, onEnter: () => gsap.to(svWords, { yPercent: 0, duration: 1, stagger: 0.12, ease: "expo.out" }) });
        const picks = [".sv-card1 li.on", ".sv-card2 li.on"];
        gsap.set(picks, { "--dot": 0, backgroundColor: "rgba(198,96,31,0)" });
        const pick = { "--dot": 1, backgroundColor: "rgba(198,96,31,.08)", duration: 0.45, ease: "back.out(3)" };
        gsap
          .timeline({ scrollTrigger: { trigger: ".sv-art", start: "top 78%", once: true } })
          .from(".sv-disc", { scale: 0, transformOrigin: "50% 50%", duration: 0.9, ease: "back.out(1.7)" })
          .from(".sv-clock p", { opacity: 0, y: 10, duration: 0.5 }, "-=.4")
          .fromTo(".sv-ring", { drawSVG: "0%" }, { drawSVG: "100%", duration: 1.6, ease: "power2.inOut" }, 0.2)
          .from(".sv-card", { y: 60, opacity: 0, stagger: 0.18, duration: 0.9, ease: "power3.out" }, 0.3)
          .to(picks[0], pick, ">-0.2")
          .to(picks[1], pick, "+=.35");
      }

      /* ===== final ===== */
      gsap.from(".final .mark", { rotate: -25, scale: 0.6, opacity: 0, duration: 1.4, ease: "elastic.out(1,.4)", scrollTrigger: { trigger: ".final", start: "top 70%", once: true } });

      cleanups.push(() => mm.revert());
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
      cleanups.forEach((f) => f());
      ctx.revert();
      tickers.forEach((fn) => gsap.ticker.remove(fn));
      lenis.destroy();
      created.forEach((el) => el.remove());
    };
  }, [s]);

  return null;
}
