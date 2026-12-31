import "server-only";
import { resolveMx } from "node:dns/promises";
import { getCourse, type CourseKey } from "@/i18n/course";
import { tourPath } from "@/i18n/dictionaries";
import type { Answers } from "./course";
import { org, site, social } from "./site";

/**
 * The confirmation e-mail of a course sign-up, in the look of Mizan's other e-mails (supabase/templates): tables and inline styles, the only shape every mail
 * program draws alike. Sent through Resend with the names the app uses: RESEND_API_KEY (sending access only) and MIZAN_MAIL_FROM.
 *
 * The banner (public/email) carries the logo and the headline in the brand's own type, which mail programs cannot load; its alt text says the same words.
 * Anyone can type anyone's address into the form, so the message carries nothing a stranger could use it to say: no free text of the form but a first name made
 * of ordinary Arabic or Latin letters, and the last three digits of the phone number.
 */
export const mailReady = () => Boolean(process.env.RESEND_API_KEY?.trim() && process.env.MIZAN_MAIL_FROM?.trim());

const esc = (s: string) => s.replace(/[&<>"']/g, (ch) => `&#${ch.charCodeAt(0)};`);
const NAME = /^(?=.{2,20}$)(?:[A-Za-zÀ-ÖØ-öø-ÿ]+|(?:[\u0621-\u063A\u0641-\u064A][\u064B-\u0652]{0,2})+)$/;
const firstName = (full: string) => { const first = full.split(" ")[0]; return NAME.test(first) ? first : ""; };

/** Does the address's domain take mail at all? A mistyped one bounces. Only a name server that is slow or out of reach counts as yes: that is not the visitor's fault. */
export async function receivesMail(email: string): Promise<boolean> {
  let late: ReturnType<typeof setTimeout> | undefined;
  try {
    const mx = await Promise.race([resolveMx(email.slice(email.indexOf("@") + 1)), new Promise<null>((ok) => { late = setTimeout(() => ok(null), 2_500); })]);
    return mx === null || mx.some((r) => r.exchange && r.exchange !== ".");
  } catch (e) {
    return ["ETIMEOUT", "ECONNREFUSED"].includes((e as { code?: string }).code ?? "");
  } finally {
    clearTimeout(late);
  }
}

export function confirmation(lang: "ar" | "en", a: Answers) {
  const c = getCourse(lang);
  const rtl = lang === "ar";
  const start = rtl ? "right" : "left";
  const name = firstName(a.full_name);
  const hello = name ? `${c.mHello} ${name}${rtl ? "،" : ","}` : `${c.mHello}${rtl ? "،" : ","}`;
  const phone = `\u2022\u2022\u2022\u2022\u2022\u2022\u2022 ${a.whatsapp.slice(-3)}`;
  const topics = a.topics.map((k) => c[`topics_${k}` as CourseKey]);
  const cert = c[`certificate_${a.certificate}` as CourseKey];
  const tour = new URL(tourPath(lang), site.url).toString();
  const wa = `https://wa.me/${site.whatsappNumber.replace(/\D/g, "")}`;
  const font = "font-family:'Segoe UI',Tahoma,Arial,sans-serif;";
  const asset = (f: string) => esc(new URL(`/email/${f}`, site.url).toString());
  const p = (html: string, extra = "") => `<p style="margin:0 0 14px;font-size:17px;line-height:1.9;color:#2a4045;${extra}">${html}</p>`;
  /** A section's title between two hairlines, as on a printed certificate. */
  const title = (words: string) => `
                <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:36px 0 18px;"><tr>
                  <td width="50%" style="font-size:0;line-height:0;"><div style="height:1px;background:#d9b48f;">&nbsp;</div></td>
                  <td style="${font}padding:0 16px;white-space:nowrap;font-size:18px;font-weight:600;line-height:1.4;color:#9a4710;">${esc(words)}</td>
                  <td width="50%" style="font-size:0;line-height:0;"><div style="height:1px;background:#d9b48f;">&nbsp;</div></td>
                </tr></table>`;
  const row = (label: string, value: string, last = false) => {
    const td = `${font}padding:14px 0;${last ? "" : "border-bottom:1px solid #e4d8c5;"}line-height:1.8;text-align:${start};`;
    return `
                  <tr><td valign="top" width="36%" style="${td}padding-${rtl ? "left" : "right"}:12px;font-size:15px;color:#4a6366;">${esc(label)}</td><td valign="top" style="${td}font-size:16px;font-weight:600;color:#0f3d3e;">${value}</td></tr>`;
  };
  const step = (n: string, head: string, body: string) => `
                  <tr>
                    <td valign="top" width="58" style="padding:0 0 20px;"><table role="presentation" cellpadding="0" cellspacing="0"><tr><td width="42" height="42" align="center" style="${font}width:42px;height:42px;background:#0f3d3e;border-bottom:3px solid #c6601f;font-size:16px;font-weight:600;color:#f4ede2;">${n}</td></tr></table></td>
                    <td valign="top" style="${font}padding:0 0 20px;text-align:${start};"><span style="display:block;font-size:17px;font-weight:600;line-height:1.6;color:#0f3d3e;">${esc(head)}</span><span style="display:block;font-size:15.5px;line-height:1.8;color:#2a4045;">${esc(body)}</span></td>
                  </tr>`;
  const accounts = social.map((s) => `<a href="${esc(s.url)}" style="color:#f3c9a6;text-decoration:none;">${esc(s.name)}</a>`).join(" &nbsp;&middot;&nbsp; ");

  const html = `<!doctype html>
<html lang="${lang}" dir="${rtl ? "rtl" : "ltr"}">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <meta name="color-scheme" content="light only" />
  <meta name="supported-color-schemes" content="light" />
  <title>${esc(c.mSubject)}</title>
  <style>@media (max-width:480px){.in{padding:30px 20px 34px!important}.out{padding:0!important}.fr{padding:8px!important}.ft{padding:26px 22px 34px!important}}</style>
</head>
<body style="margin:0;padding:0;background:#e9e1d4;">
  <div style="display:none;max-height:0;overflow:hidden;opacity:0;">${esc(c.mPre)}</div>
  <table role="presentation" width="100%" cellpadding="0" cellspacing="0" dir="${rtl ? "rtl" : "ltr"}" bgcolor="#e9e1d4" style="background:#e9e1d4;">
    <tr>
      <td class="out" align="center" style="padding:36px 12px;">
        <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:600px;background:#fbf7f0;">
          <tr>
            <td align="center" bgcolor="#0f3d3e" style="background:#0f3d3e;">
              <img src="${asset(`banner-${lang}.jpg`)}" width="600" alt="${esc(c.mBanner)}" style="${font}display:block;width:100%;height:auto;border:0;font-size:26px;font-weight:600;line-height:1.6;color:#f4ede2;text-align:center;" />
            </td>
          </tr>
          <tr>
            <td class="fr" style="padding:16px;">
              <table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border:1px solid #d9b48f;"><tr>
              <td class="in" style="${font}padding:40px 40px 44px;">
                <h1 style="margin:0 0 14px;font-size:28px;line-height:1.5;font-weight:600;color:#0f3d3e;text-align:center;">${esc(hello)}</h1>
                ${p(esc(c.mIntro), "text-align:center;")}
                ${title(c.mYours)}
                <table role="presentation" width="100%" cellpadding="0" cellspacing="0">${row(c.mPhone, `<span dir="ltr">${esc(phone)}</span>`)}${row(c.mTopics, topics.map(esc).join("<br />"))}${row(c.mCert, esc(cert), true)}
                </table>
                ${title(c.mNext)}
                <table role="presentation" width="100%" cellpadding="0" cellspacing="0">${step("1", c.s2t, c.s2p)}${step("2", c.s3t, c.s3p)}${step("3", c.s4t, c.s4p)}
                </table>
                <table role="presentation" cellpadding="0" cellspacing="0" align="center" style="margin:18px auto 0;">
                  <tr><td align="center" bgcolor="#c6601f" style="background:#c6601f;"><a href="${esc(tour)}" style="${font}display:block;padding:18px 38px;font-size:17px;font-weight:600;line-height:22px;color:#0a0f14;text-decoration:none;">${esc(c.mCta)}</a></td></tr>
                </table>
              </td></tr></table>
            </td>
          </tr>
          <tr>
            <td class="ft" align="center" bgcolor="#0a2628" style="${font}background:#0a2628;border-top:4px solid #c6601f;padding:32px 40px 38px;font-size:15px;line-height:1.9;color:#eadcc8;text-align:center;">
              <a href="${esc(site.url)}" style="color:#ffffff;text-decoration:none;"><img src="${asset("logo.png")}" width="92" height="56" alt="${rtl ? "ميزان" : "Mizan"}" style="${font}display:inline-block;border:0;font-size:22px;font-weight:600;color:#ffffff;" /></a>
              <p style="margin:14px 0 16px;">${esc(c.mFix)} <a href="${esc(wa)}" style="color:#f3c9a6;font-weight:600;">${esc(c.mFixWa)}</a>.</p>
              <p dir="ltr" style="margin:0 0 18px;font-size:14px;">${accounts}</p>
              <p style="margin:0;font-size:12.5px;line-height:1.8;color:#b9c2bd;">${esc(c.mNotYou)}</p>
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</body>
</html>`;

  const text = [
    c.mTitle, "", hello, c.mIntro, "", `${c.mYours}:`, `- ${c.mPhone}: ${phone}`, `- ${c.mTopics}: ${topics.join(rtl ? "، " : "; ")}`, `- ${c.mCert}: ${cert}`,
    "", c.mNext, `1. ${c.s2p}`, `2. ${c.s3p}`, `3. ${c.s4p}`, "", `${c.mCta}: ${tour}`, "", `${c.mFix} ${c.mFixWa}: ${wa}`, "", c.mNotYou,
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
