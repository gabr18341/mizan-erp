import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { inviteUrl } from "@/lib/actions/invite-link";

// The invitation e-mail (T010): Arabic, right to left, or English for a company that prints in English. Pure: built and tested without a network;
// src/lib/mail/resend.ts sends it. One button. No picture and no tracking pixel: the wordmark is text, as in the account e-mails (supabase/templates).
// The company's and the inviter's names are what their owners typed: one line, no control or direction character, cut, and escaped.

export type InviteEmailInput = {
  lang: "ar" | "en";
  companyName: string;
  /** The inviter's name as he typed it, and the e-mail of his account (proved by Supabase): said when he has no name. */
  inviterName: string | null;
  inviterEmail?: string | null;
  invitedEmail: string;
  /** A role code (roles.*). */
  role: string;
  /** ISO time. */
  expiresAt: string;
  origin: string;
  token: string;
};

const TEXT = {
  ar: {
    dir: "rtl", start: "right", brand: "ميزان", other: "left",
    subject: (c: string) => `دعوة للانضمام إلى ${c} في ميزان`,
    title: (c: string) => `انضم إلى ${c}`,
    lead: (who: string, c: string) => `وصلتك هذه الدعوة من ${who} للعمل في ${c} على نظام ميزان.`,
    leadNoName: (c: string) => `وصلتك دعوة للعمل في ${c} على نظام ميزان.`,
    company: "الشركة", role: "دورك", email: "بريد الدعوة", until: "صالحة حتى",
    button: "انضم إلى الشركة",
    how: "تفتح لك صفحة واحدة: نرسل رمزاً إلى هذا البريد، تكتبه فيها، ثم تختار كلمة مرور فتدخل الشركة.",
    copy: "إن لم يعمل الزر فانسخ هذا الرابط إلى المتصفح:",
    ignore: "الدعوة لهذا البريد وحده وتُستعمل مرة واحدة. إن لم تكن تنتظرها فتجاهل الرسالة ولن يتغير شيء.",
  },
  en: {
    dir: "ltr", start: "left", brand: "Mizan", other: "right",
    subject: (c: string) => `You are invited to join ${c} on Mizan`,
    title: (c: string) => `Join ${c}`,
    lead: (who: string, c: string) => `${who} invites you to work in ${c} on Mizan.`,
    leadNoName: (c: string) => `You are invited to work in ${c} on Mizan.`,
    company: "Company", role: "Your role", email: "Invited email", until: "Valid until",
    button: "Join the company",
    how: "It opens one page: we send a code to this email, you type it there, choose a password, and you are inside the company.",
    copy: "If the button does not work, copy this link into your browser:",
    ignore: "The invitation is for this email only and works once. If you were not expecting it, ignore this message and nothing will change.",
  },
} as const;

const esc = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;").replace(/'/g, "&#39;");
/** A name as one line: without control, line or direction characters, cut to `max`. */
const oneLine = (s: string, max = 120) => s.replace(/[\u0000-\u001f\u007f-\u009f\u200e\u200f\u2028\u2029\u202a-\u202e\u2066-\u2069]+/g, " ").replace(/\s+/g, " ").trim().slice(0, max);

/**
 * A name in a message that our domain sends: nothing in it may read as an address or a web link, because a mail reader makes a link of it by itself («evil.com»,
 * «www.evil», «a@b.com»). Such a word is taken apart with spaces: the name stays readable, and there is nothing to press. Look-alike dots and slashes count.
 */
const nameOnly = (s: string) => oneLine(s.normalize("NFKC").replace(/[\u200b-\u200d\u2060\ufeff]/g, "").replace(/[\u3002\u2024\ufe52]/g, "."), 200)
  .split(" ").map((w) => (/:\/|\/\/|@|^www\b|[\p{L}\p{N}]\.[\p{L}\p{N}-]{2,}|\d\.\d+\.\d/iu.test(w) ? w.replace(/[.:/@\\?#=&%]+/g, " ") : w)).join(" ").replace(/\s+/g, " ").trim().slice(0, 120);

/** «31 ديسمبر 2026، 9:22 ص» in Khartoum, whatever the server's own zone. */
export function inviteExpiryText(iso: string, lang: "ar" | "en"): string {
  return new Intl.DateTimeFormat(lang === "en" ? "en-GB" : "ar-SD-u-nu-latn", { dateStyle: "long", timeStyle: "short", timeZone: "Africa/Khartoum" }).format(new Date(iso));
}

export function buildInviteEmail(i: InviteEmailInput): { subject: string; text: string; html: string } {
  const t = TEXT[i.lang];
  const company = nameOnly(i.companyName);
  const who = (i.inviterName ? nameOnly(i.inviterName) : "") || (i.inviterEmail ? oneLine(i.inviterEmail, 254) : "");
  const roles = (i.lang === "en" ? en : ar).roles as Record<string, string>;
  const role = roles[i.role] ?? i.role;
  const url = inviteUrl(i.origin, i.token);
  const until = inviteExpiryText(i.expiresAt, i.lang);
  const lead = who ? t.lead(who, company) : t.leadNoName(company);
  // a value that is Latin inside an Arabic page keeps its own direction
  const iso = (s: string) => `<bdi dir="auto" style="unicode-bidi:isolate;">${esc(s)}</bdi>`;
  // by a function: in a replacement TEXT «$&» and «$'» are orders, and a company may be called so
  const fill = (s: string) => s.replace(/[\u0001\u0002]/g, (c) => iso(c === "\u0001" ? who : company));
  const leadHtml = who ? fill(t.lead("\u0001", "\u0002")) : fill(t.leadNoName("\u0002"));
  const rows: [string, string][] = [[t.role, esc(role)], [t.email, `<bdi dir="ltr" style="unicode-bidi:isolate;">${esc(i.invitedEmail)}</bdi>`], [t.until, esc(until)]];
  const font = "font-family:Tahoma,'Segoe UI',Arial,sans-serif;";
  const subject = t.subject(company);
  const text = [t.title(company), "", lead, "", `${t.role}: ${role}`, `${t.email}: ${i.invitedEmail}`, `${t.until}: ${until}`, "", `${t.button}: ${url}`, "", t.how, "", t.ignore].join("\n");
  const html = `<!doctype html>
<html lang="${i.lang}" dir="${t.dir}">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <meta name="color-scheme" content="light" />
    <title>${esc(subject)}</title>
  </head>
  <body style="margin:0;padding:0;background:#f7f3ec;">
    <div style="display:none;max-height:0;overflow:hidden;">${esc(lead)}</div>
    <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f7f3ec;">
      <tr>
        <td align="center" style="padding:24px 12px;">
          <table role="presentation" dir="${t.dir}" width="100%" cellpadding="0" cellspacing="0" style="max-width:480px;background:#ffffff;border:1px solid #e4dacb;">
            <tr>
              <td style="padding:20px 24px;background:#0f3d3e;${font}font-size:22px;font-weight:600;color:#ffffff;text-align:${t.start};">${t.brand}</td>
            </tr>
            <tr>
              <td style="padding:28px 24px 24px;${font}color:#0a0f14;text-align:${t.start};">
                <h1 style="margin:0 0 12px;font-size:24px;line-height:1.4;font-weight:600;color:#0a0f14;">${fill(t.title("\u0002"))}</h1>
                <p style="margin:0 0 20px;font-size:16px;line-height:1.7;color:#2a4045;">${leadHtml}</p>
                <table role="presentation" dir="${t.dir}" width="100%" cellpadding="0" cellspacing="0" style="border-top:1px solid #e4dacb;margin:0 0 24px;">
${rows.map(([k, v]) => `                  <tr>
                    <td style="padding:10px 0;border-bottom:1px solid #e4dacb;${font}font-size:14px;line-height:1.6;color:#4a6366;white-space:nowrap;vertical-align:top;text-align:${t.start};">${k}</td>
                    <td style="padding:10px 12px;border-bottom:1px solid #e4dacb;${font}font-size:15px;line-height:1.6;font-weight:600;color:#0a0f14;text-align:${t.start};word-break:break-word;">${v}</td>
                  </tr>`).join("\n")}
                </table>
                <table role="presentation" cellpadding="0" cellspacing="0" width="100%">
                  <tr>
                    <td align="center" style="background:#0f3d3e;">
                      <a href="${esc(url)}" style="display:block;padding:16px 24px;${font}font-size:17px;font-weight:600;line-height:20px;color:#ffffff;text-decoration:none;text-align:center;">${t.button}</a>
                    </td>
                  </tr>
                </table>
                <p style="margin:16px 0 0;font-size:14px;line-height:1.7;color:#4a6366;">${t.how}</p>
                <p style="margin:24px 0 0;padding-top:16px;border-top:1px solid #e4dacb;font-size:13px;line-height:1.6;color:#4a6366;">${t.ignore}</p>
                <p style="margin:12px 0 0;font-size:12px;line-height:1.6;color:#4a6366;">${t.copy}<br /><span dir="ltr" style="unicode-bidi:isolate;word-break:break-all;color:#2e6f73;">${esc(url)}</span></p>
              </td>
            </tr>
          </table>
        </td>
      </tr>
    </table>
  </body>
</html>
`;
  return { subject, text, html };
}
