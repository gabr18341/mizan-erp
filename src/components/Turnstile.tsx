"use client";

import { useLocale } from "next-intl";
import { useEffect, useRef, useState } from "react";

// Cloudflare Turnstile (TRD 07 section 1.1), optional by env: with NEXT_PUBLIC_TURNSTILE_SITE_KEY unset (dev, CI)
// nothing renders and no token is sent. When set, enable CAPTCHA protection in the Supabase dashboard as well:
// Supabase then rejects auth calls that carry no valid token. The official script is loaded here, no dependency.

type TurnstileApi = {
  render: (el: HTMLElement, opts: Record<string, unknown>) => string;
  remove: (id: string) => void;
};
declare global {
  interface Window {
    turnstile?: TurnstileApi;
  }
}

const SITE_KEY = process.env.NEXT_PUBLIC_TURNSTILE_SITE_KEY;
const SCRIPT_SRC = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit";

export const turnstileEnabled = Boolean(SITE_KEY);

let loading: Promise<void> | undefined;
function loadScript(): Promise<void> {
  if (window.turnstile) return Promise.resolve();
  loading ??= new Promise<void>((resolve, reject) => {
    const script = document.createElement("script");
    script.src = SCRIPT_SRC;
    script.async = true;
    script.onload = () => resolve();
    script.onerror = () => {
      loading = undefined; // allow a retry on the next mount (flaky connection)
      reject(new Error("turnstile script failed to load"));
    };
    document.head.appendChild(script);
  });
  return loading;
}

/** Token state for one form. Tokens are single use: call `reset()` after every attempt that reached Supabase. */
export function useTurnstile() {
  const [token, setToken] = useState<string | undefined>(undefined);
  const [round, setRound] = useState(0);
  return {
    enabled: turnstileEnabled,
    token,
    round,
    setToken,
    reset: () => {
      setToken(undefined);
      setRound((r) => r + 1);
    },
  };
}

export function TurnstileWidget({ captcha }: { captcha: ReturnType<typeof useTurnstile> }) {
  const locale = useLocale();
  const host = useRef<HTMLDivElement>(null);
  const { setToken, round } = captcha;

  useEffect(() => {
    if (!SITE_KEY) return;
    let widgetId: string | undefined;
    let cancelled = false;
    loadScript()
      .then(() => {
        if (cancelled || !host.current || !window.turnstile) return;
        widgetId = window.turnstile.render(host.current, {
          sitekey: SITE_KEY,
          language: locale === "ar" ? "ar" : "en",
          theme: "auto",
          callback: (t: string) => setToken(t),
          "expired-callback": () => setToken(undefined),
          "error-callback": () => setToken(undefined),
        });
      })
      .catch(() => setToken(undefined));
    return () => {
      cancelled = true;
      if (widgetId && window.turnstile) window.turnstile.remove(widgetId);
    };
  }, [locale, round, setToken]);

  return SITE_KEY ? <div ref={host} data-testid="turnstile" /> : null;
}
