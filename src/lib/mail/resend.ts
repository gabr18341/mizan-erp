import "server-only";

// The one place that sends an e-mail of the app: the Resend HTTP API (no SDK dependency). Server only: the key is read from the environment here
// and goes nowhere but the Authorization header. It never throws: a missing setting, a refusal or a network failure is logged and answered, and the
// caller carries on. The log never holds the key, a recipient, the subject or a word of the message: an invitation's link is a secret.
//   RESEND_API_KEY    the Resend API key (sending access is enough)
//   MIZAN_MAIL_FROM   the sender, on a domain verified in Resend, e.g. "Mizan <no-reply@mizan-erp-sd.com>"
//   RESEND_BASE_URL   only for tests (the name Resend's own SDK reads): another address of the API, on this machine

export type MailEnv = Partial<Record<"RESEND_API_KEY" | "MIZAN_MAIL_FROM" | "RESEND_BASE_URL", string | undefined>>;
export type MailDeps = { env?: MailEnv; fetcher?: typeof fetch; log?: (msg: string, data: Record<string, unknown>) => void };
export type SendResult = { sent: true } | { sent: false; reason: string };
export type Mail = {
  to: string[]; subject: string; html: string; text: string;
  /** A retried send under the same key never mails twice (Resend keeps the key 24 hours). */
  idempotencyKey: string;
  /** What the log calls it («subscription email»), and what tells one from another there (a number or an id; never a secret). */
  what: string; ref: Record<string, string>;
};

const RESEND = "https://api.resend.com";

/** The API's address: another one only on this machine, so that a wrong setting can never send the key and a message elsewhere. */
function endpoint(base: string | undefined): string {
  try {
    const u = new URL(base ?? RESEND);
    if (["127.0.0.1", "localhost"].includes(u.hostname)) return `${u.origin}/emails`;
  } catch {
    // not a URL: the API itself
  }
  return `${RESEND}/emails`;
}

/** Can an e-mail leave at all? (both settings are there) */
export const mailConfigured = (env: MailEnv = process.env as MailEnv): boolean => !!env.RESEND_API_KEY?.trim() && !!env.MIZAN_MAIL_FROM?.trim();

export async function sendMail(mail: Mail, deps: MailDeps = {}): Promise<SendResult> {
  const env = deps.env ?? (process.env as MailEnv);
  const log = deps.log ?? ((msg, data) => console.error(msg, data));
  const key = env.RESEND_API_KEY?.trim();
  const from = env.MIZAN_MAIL_FROM?.trim();
  if (!key || !from || mail.to.length === 0) {
    log(`${mail.what} skipped`, { reason: "not_configured", ...mail.ref });
    return { sent: false, reason: "not_configured" };
  }
  try {
    const res = await (deps.fetcher ?? fetch)(endpoint(env.RESEND_BASE_URL), {
      method: "POST",
      headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json", "Idempotency-Key": mail.idempotencyKey },
      body: JSON.stringify({ from, to: mail.to, subject: mail.subject, html: mail.html, text: mail.text }),
      signal: AbortSignal.timeout(8000),
    });
    if (!res.ok) {
      log(`${mail.what} refused`, { status: res.status, ...mail.ref });
      return { sent: false, reason: `http_${res.status}` };
    }
    return { sent: true };
  } catch {
    log(`${mail.what} failed`, { reason: "network", ...mail.ref });
    return { sent: false, reason: "network" };
  }
}
