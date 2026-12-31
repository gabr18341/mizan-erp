"use client";

import { useCallback, useEffect, useRef } from "react";

type Api = {
  render: (el: HTMLElement, o: Record<string, unknown>) => string;
  reset: (id: string) => void;
  remove: (id: string) => void;
};
declare global {
  interface Window { turnstile?: Api }
}

const SRC = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit";
let loading: Promise<void> | null = null;

/** One script for the page, asked for again after a failure (a weak line). */
function load() {
  loading ??= new Promise<void>((ok, no) => {
    if (window.turnstile) return ok();
    const s = document.createElement("script");
    s.src = SRC;
    s.async = true;
    s.onload = () => ok();
    s.onerror = () => { loading = null; s.remove(); no(new Error("turnstile")); };
    document.head.append(s);
  });
  return loading;
}

/**
 * Cloudflare's bot check, unseen unless it needs the visitor. It loads only when the form comes near, so the page itself stays light.
 * getToken() waits for a token and gives null when none comes; a token works once, so reset() asks for the next.
 */
export function useTurnstile(siteKey: string, lang: string) {
  const box = useRef<HTMLDivElement>(null);
  const widget = useRef<string | null>(null);
  const token = useRef("");
  const waiting = useRef<((t: string) => void) | null>(null);

  const start = useCallback(async () => {
    await load();
    if (widget.current || !box.current || !window.turnstile) return;
    widget.current = window.turnstile.render(box.current, {
      sitekey: siteKey, action: "course", language: lang, theme: "light", size: "flexible", appearance: "interaction-only",
      callback: (t: string) => { token.current = t; waiting.current?.(t); waiting.current = null; },
      "expired-callback": () => { token.current = ""; },
      "error-callback": () => { token.current = ""; return true; },
    });
  }, [siteKey, lang]);

  useEffect(() => {
    if (!siteKey || !box.current) return;
    const near = new IntersectionObserver((es) => {
      if (!es.some((e) => e.isIntersecting)) return;
      near.disconnect();
      start().catch(() => { /* asked for again on sending */ });
    }, { rootMargin: "1200px" });
    near.observe(box.current);
    return () => {
      near.disconnect();
      if (widget.current) window.turnstile?.remove(widget.current);
      widget.current = null;
    };
  }, [siteKey, start]);

  const getToken = useCallback(async (): Promise<string | null> => {
    if (!siteKey) return ""; // development only: the server refuses an empty token in production
    if (token.current) return token.current;
    await start(); // throws when the script cannot load: the form says the connection failed
    if (token.current) return token.current;
    return new Promise((ok) => {
      const late = setTimeout(() => { waiting.current = null; ok(null); }, 60_000); // the visitor may have a box to tick
      waiting.current = (t) => { clearTimeout(late); ok(t); };
    });
  }, [siteKey, start]);

  const reset = useCallback(() => {
    token.current = "";
    if (widget.current) window.turnstile?.reset(widget.current);
  }, []);

  return { box, getToken, reset };
}
