import "server-only";
import { getCourse, type CourseKey } from "@/i18n/course";
import { tourPath } from "@/i18n/dictionaries";
import type { Answers } from "./course";
import { org, site } from "./site";

/**
 * The confirmation e-mail of a course sign-up, in the look of Mizan's other e-mails (supabase/templates): tables and inline styles, the only shape every mail
 * program draws alike. Sent through Resend with the names the app uses: RESEND_API_KEY (sending access only) and MIZAN_MAIL_FROM.
 *
 * Anyone can type anyone's address into the form, so the message carries nothing a stranger could use it to say: no free text of the form but a first name made
 * of letters, and the phone number with its middle hidden.
 */
export const mailReady = () => Boolean(process.env.RESEND_API_KEY?.trim() && process.env.MIZAN_MAIL_FROM?.trim());

const esc = (s: string) => s.replace(/[&<>"']/g, (ch) => `&#${ch.charCodeAt(0)};`);
const firstName = (full: string) => (/^[\p{L}\p{M}]{2,20}$/u.test(full.split(" ")[0]) ? full.split(" ")[0] : "");

export function confirmation(lang: "ar" | "en", a: Answers) {
  const c = getCourse(lang);
  const rtl = lang === "ar";
  const start = rtl ? "right" : "left";
  const name = firstName(a.full_name);
  const hello = name ? `${c.mHello} ${name}${rtl ? "،" : ","}` : `${c.mHello}${rtl ? "،" : ","}`;
  const phone = `+${a.whatsapp.slice(0, 4)}\u2022\u2022\u2022\u2022${a.whatsapp.slice(-4)}`;
  const topics = a.topics.map((k) => c[`topics_${k}` as CourseKey]);
  const cert = c[`certificate_${a.certificate}` as CourseKey];
  const tour = new URL(tourPath(lang), site.url).toString();
  const wa = `https://wa.me/${site.whatsappNumber.replace(/\D/g, "")}`;
  const font = "font-family:Tahoma,'Segoe UI',Arial,sans-serif;";
  const row = (label: string, html: string, last = false) => `
                <tr>
                  <td valign="top" style="${font}padding:12px 0;${last ? "" : "border-bottom:1px solid #e4dacb;"}width:36%;font-size:14px;line-height:1.7;color:#4a6366;text-align:${start};">${esc(label)}</td>
                  <td valign="top" style="${font}padding:12px 0;${last ? "" : "border-bottom:1px solid #e4dacb;"}font-size:15px;line-height:1.7;color:#0a0f14;text-align:${start};">${html}</td>
                </tr>`;
  const p = (text: string) => `<p style="margin:0 0 12px;font-size:16px;line-height:1.8;color:#2a4045;">${text}</p>`;
  const h2 = (text: string) => `<h2 style="margin:28px 0 8px;font-size:17px;line-height:1.5;font-weight:600;color:#0f3d3e;">${esc(text)}</h2>`;

  const html = `<!doctype html>
<html lang="${lang}" dir="${rtl ? "rtl" : "ltr"}">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <meta name="color-scheme" content="light" />
  <title>${esc(c.mSubject)}</title>
</head>
<body style="margin:0;padding:0;background:#f7f3ec;">
  <div style="display:none;max-height:0;overflow:hidden;opacity:0;">${esc(c.mPre)}</div>
  <table role="presentation" width="100%" cellpadding="0" cellspacing="0" dir="${rtl ? "rtl" : "ltr"}" style="background:#f7f3ec;">
    <tr>
      <td align="center" style="padding:28px 12px;">
        <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:560px;background:#ffffff;border:1px solid #e4dacb;">
          <tr>
            <td style="padding:10px 28px;background:#0f3d3e;border-bottom:4px solid #c6601f;text-align:${start};">
              <img src="${esc(new URL("/logo.png", site.url).toString())}" width="68" height="68" alt="${rtl ? "ميزان" : "Mizan"}" style="${font}display:inline-block;border:0;font-size:22px;font-weight:600;line-height:68px;color:#ffffff;" />
            </td>
          </tr>
          <tr>
            <td style="${font}padding:32px 28px 28px;color:#0a0f14;text-align:${start};">
              <h1 style="margin:0 0 16px;font-size:24px;line-height:1.5;font-weight:600;color:#0a0f14;">${esc(c.mTitle)}</h1>
              ${p(esc(hello))}
              ${p(esc(c.mIntro))}
              ${h2(c.mYours)}
              <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-top:2px solid #0f3d3e;">${row(c.mPhone, `<span dir="ltr">${esc(phone)}</span>`)}${row(c.mTopics, topics.map(esc).join("<br />"))}${row(c.mCert, esc(cert), true)}
              </table>
              ${h2(c.mNext)}
              ${p(esc(c.mNext1))}
              ${p(esc(c.mNext2))}
              <table role="presentation" cellpadding="0" cellspacing="0" align="${start}" style="margin:16px 0 0;">
                <tr><td style="background:#c6601f;"><a href="${esc(tour)}" style="${font}display:block;padding:15px 28px;font-size:16px;font-weight:600;line-height:20px;color:#0a0f14;text-decoration:none;">${esc(c.mCta)}</a></td></tr>
              </table>
            </td>
          </tr>
          <tr>
            <td style="${font}padding:20px 28px;background:#f4ede2;font-size:14px;line-height:1.8;color:#2a4045;text-align:${start};">
              ${esc(c.mFix)} <a href="${esc(wa)}" style="color:#0f3d3e;font-weight:600;">${esc(c.mFixWa)}</a>.
            </td>
          </tr>
        </table>
        <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:560px;">
          <tr><td style="${font}padding:18px 28px;font-size:12.5px;line-height:1.8;color:#4a6366;text-align:${start};">
            ${esc(c.mNotYou)}<br /><a href="${esc(site.url)}" style="color:#0f3d3e;"><span dir="ltr">${esc(new URL(site.url).host)}</span></a>
          </td></tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>`;

  const text = [
    c.mTitle, "", hello, c.mIntro, "", `${c.mYours}:`, `- ${c.mPhone}: ${phone}`, `- ${c.mTopics}: ${topics.join(rtl ? "، " : "; ")}`, `- ${c.mCert}: ${cert}`,
    "", c.mNext, c.mNext1, c.mNext2, "", `${c.mCta}: ${tour}`, "", `${c.mFix} ${c.mFixWa}: ${wa}`, "", c.mNotYou,
  ].join("\n");
  return { subject: c.mSubject, html, text };
}

/** Sends it. Never throws: the sign-up is already kept. The log holds no address and no word of the message. */
export async function confirmByMail(requestId: string, lang: "ar" | "en", a: Answers): Promise<boolean> {
  try {
    const res = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: {
        Authorization: `Bearer ${process.env.RESEND_API_KEY!.trim()}`, "Content-Type": "application/json",
        // The same form sent twice (a lost answer on a weak line) is one e-mail.
        "Idempotency-Key": `course-${requestId}`,
      },
      body: JSON.stringify({ from: process.env.MIZAN_MAIL_FROM!.trim(), to: [a.email], ...(org.email && { reply_to: org.email }), ...confirmation(lang, a) }),
      signal: AbortSignal.timeout(8_000),
    });
    if (!res.ok) console.error("course e-mail refused", res.status);
    return res.ok;
  } catch {
    console.error("course e-mail failed");
    return false;
  }
}
