import "server-only";
import { buildRequestEmail, parseAdminEmails } from "./email-payload";
import type { RequestEmailInput } from "./email-payload";

// Sends the new-request e-mail through the Resend HTTP API (no SDK dependency). Server only: the key is read from the environment here and
// goes nowhere but the Authorization header. Never throws: a missing setting, a refusal or a network failure is logged (without the key
// or the recipients) and the caller carries on (owner decision 6b: the e-mail must not block or fail the request).
//   RESEND_API_KEY      the Resend API key (sending access is enough)
//   MIZAN_ADMIN_EMAILS  the platform team's addresses, separated by commas
//   MIZAN_MAIL_FROM     the sender, on a domain verified in Resend, e.g. "Mizan <billing@mizan-erp-sd.com>"

type Env = Partial<Record<"RESEND_API_KEY" | "MIZAN_ADMIN_EMAILS" | "MIZAN_MAIL_FROM", string | undefined>>;
type Deps = { env?: Env; fetcher?: typeof fetch; log?: (msg: string, data: Record<string, unknown>) => void };
export type SendResult = { sent: true } | { sent: false; reason: string };

const RESEND_URL = "https://api.resend.com/emails";

export async function sendRequestEmail(input: RequestEmailInput, deps: Deps = {}): Promise<SendResult> {
  const env = deps.env ?? process.env;
  const log = deps.log ?? ((msg, data) => console.error(msg, data));
  const key = env.RESEND_API_KEY?.trim();
  const from = env.MIZAN_MAIL_FROM?.trim();
  const to = parseAdminEmails(env.MIZAN_ADMIN_EMAILS);
  if (!key || !from || to.length === 0) {
    log("subscription email skipped", { reason: "not_configured", request: input.number });
    return { sent: false, reason: "not_configured" };
  }
  const mail = buildRequestEmail(input);
  try {
    const res = await (deps.fetcher ?? fetch)(RESEND_URL, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${key}`,
        "Content-Type": "application/json",
        // a retried send of the same request never mails twice (Resend keeps the key 24 hours)
        "Idempotency-Key": `subscription-request/${input.requestId}`,
      },
      body: JSON.stringify({ from, to, subject: mail.subject, html: mail.html, text: mail.text }),
      signal: AbortSignal.timeout(8000),
    });
    if (!res.ok) {
      log("subscription email refused", { status: res.status, request: input.number });
      return { sent: false, reason: `http_${res.status}` };
    }
    return { sent: true };
  } catch {
    log("subscription email failed", { reason: "network", request: input.number });
    return { sent: false, reason: "network" };
  }
}
