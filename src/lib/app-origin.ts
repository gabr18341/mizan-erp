/** The app's production host (docs/ops/auth-email.md: Site URL https://app.mizan-erp-sd.com). */
export const APP_HOST = "app.mizan-erp-sd.com";

type Env = { VERCEL_ENV?: string; VERCEL_URL?: string; VERCEL_BRANCH_URL?: string };

/**
 * The origin of a link that leaves the app in an e-mail. The request's Origin is only a hint, for a forged header must never put another host behind
 * our button: this machine (development, the browser tests) and the preview deployment this code runs on are kept, anything else is the app's own host.
 */
export function mailedLinkOrigin(origin: string | null | undefined, env: Env = process.env as Env): string {
  try {
    const u = origin ? new URL(origin) : null;
    if (u && ["localhost", "127.0.0.1"].includes(u.hostname)) return u.origin;
    if (u && env.VERCEL_ENV === "preview" && [env.VERCEL_URL, env.VERCEL_BRANCH_URL].includes(u.host)) return `https://${u.host}`;
  } catch {
    // not a URL: the app's own host
  }
  return `https://${APP_HOST}`;
}
