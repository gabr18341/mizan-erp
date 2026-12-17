"use client";

import { useLocale, useTranslations } from "next-intl";
import { useEffect, useRef, useState } from "react";

// Cloudflare Turnstile (TRD 07 section 1.1), optional by env: with NEXT_PUBLIC_TURNSTILE_SITE_KEY unset (dev, CI)
// nothing renders and no token is sent. When set, enable CAPTCHA protection in the Supabase dashboard as well:
// Supabase then rejects auth calls that carry no valid token. The official script is loaded here, no dependency.
// Forms keep their submit button disabled until a token exists (`blocked`), and a script that cannot load (unstable
// connections are common) shows a visible retry line instead of a button that silently never enables.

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
      script.remove();
      loading = undefined; // allow a retry
      reject(new Error("turnstile script failed to load"));
    };
    document.head.appendChild(script);
  });
  return loading;
}

/** Token state for one form. Tokens are single use: call `reset()` after every attempt that reached Supabase. */
export function useTurnstile() {
  const [token, setToken] = useState<string | undefined>(undefined);
  const [failed, setFailed] = useState(false);
  const [round, setRound] = useState(0);
  return {
    enabled: turnstileEnabled,
    token,
    failed,
    round,
    setToken,
    setFailed,
    /** True while CAPTCHA is configured and no token exists yet: the submit button stays disabled. */
    blocked: turnstileEnabled && !token,
    reset: () => {
      setToken(undefined);
      setFailed(false);
      setRound((r) => r + 1);
    },
  };
}

/**
 * `action`: which form the token is for (login, signup, forgot, resend): shown per form in Cloudflare's analytics (T005 Task 13b).
 * The script loads only here, when this form is on screen with a site key set: no other page and no build without the key pays for it.
 */
export function TurnstileWidget({ captcha, action }: { captcha: ReturnType<typeof useTurnstile>; action: "login" | "signup" | "forgot" | "resend" }) {
  const locale = useLocale();
  const t = useTranslations("auth");
  const host = useRef<HTMLDivElement>(null);
  const { setToken, setFailed, round } = captcha;

  useEffect(() => {
    if (!SITE_KEY) return;
    let widgetId: string | undefined;
    let cancelled = false;
    loadScript()
      .then(() => {
        if (cancelled || !host.current || !window.turnstile) return;
        widgetId = window.turnstile.render(host.current, {
          sitekey: SITE_KEY,
          action,
          language: locale === "ar" ? "ar" : "en",
          theme: "auto",
          callback: (tok: string) => setToken(tok),
          "expired-callback": () => setToken(undefined),
          "error-callback": () => setToken(undefined),
        });
      })
      .catch(() => {
        if (!cancelled) setFailed(true);
      });
    return () => {
      cancelled = true;
      if (widgetId && window.turnstile) window.turnstile.remove(widgetId);
    };
  }, [locale, round, setToken, setFailed, action]);

  if (!SITE_KEY) return null;
  return (
    <>
      <div ref={host} data-testid="turnstile" />
      {captcha.failed ? (
        <p className="mz-meta" role="alert">
          {t("captchaLoadFailed")}{" "}
          <button type="button" className="mz-link mz-link--tap" onClick={captcha.reset}>
            {t("captchaRetry")}
          </button>
        </p>
      ) : null}
    </>
  );
}
