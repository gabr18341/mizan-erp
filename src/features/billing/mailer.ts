import "server-only";
import { sendMail } from "@/lib/mail/resend";
import type { MailDeps, MailEnv, SendResult } from "@/lib/mail/resend";
import { buildRequestEmail, parseAdminEmails } from "./email-payload";
import type { RequestEmailInput } from "./email-payload";

// The new-request e-mail to the platform team, through the app's mailer (src/lib/mail/resend.ts). Never throws: the e-mail must not block or fail
// the request (owner decision 6b).
//   MIZAN_ADMIN_EMAILS  the platform team's addresses, separated by commas

type Env = MailEnv & { MIZAN_ADMIN_EMAILS?: string | undefined };
type Deps = Omit<MailDeps, "env"> & { env?: Env };
export type { SendResult };

export async function sendRequestEmail(input: RequestEmailInput, deps: Deps = {}): Promise<SendResult> {
  const env = deps.env ?? (process.env as Env);
  return sendMail({ ...buildRequestEmail(input), to: parseAdminEmails(env.MIZAN_ADMIN_EMAILS), idempotencyKey: `subscription-request/${input.requestId}`,
    what: "subscription email", ref: { request: input.number } }, { ...deps, env });
}
