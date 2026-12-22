// The WhatsApp texts and the refusals of the two sends that carry a customer's statement link (T7-C): «ذكّر بالدين» on the debts list and
// «أرسل الرصيد» on the statement page. Pure: the components only open the window. Nothing is sent by itself, and nothing here talks to
// WhatsApp's API: the text goes into a wa.me link the user presses send on.
import { errorMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { renderTemplate, withLinkPlaceholder, withTotalPlaceholder } from "@/lib/whatsapp";

const LINK = "{link}";
/** A label longer than this is a sentence of the company's (it may say how to pay): only its colon goes. */
const LABEL_WORDS = 5;
/** What a label may hold: up to the last punctuation, bracket, line, placeholder or DIGIT before it, so an amount or an account number is never cut. */
const LABEL = /[^\n.!?؟…؛;:،,|–—\-()[\]{}«»"“”\d٠-٩]*$/;
const SOFT_END = /[ \t]*[،,;؛|–—•-]+$/;
const PUNCT_START = /^[.!،,;؛|–—-]+[ \t]*/;

/**
 * A company text that is sent without a link (T007c): `{link}` goes, with the label that introduces it («كشف حسابك: {link}», the label on
 * the line above too), the brackets that held it alone, the separator left hanging and the line left empty. Everything else stays word for
 * word: the text may hold the company's payment details. "" when nothing else was in it.
 */
export function withoutLink(template: string): string {
  let s = template.replace(/\r\n?/g, "\n");
  for (let i = s.indexOf(LINK); i >= 0; i = s.indexOf(LINK)) s = cutLink(s.slice(0, i), s.slice(i + LINK.length));
  return s.trim();
}

function cutLink(before: string, after: string): string {
  const unwrap = () => {
    while (/[([«"“][ \t]*$/.test(before) && /^[ \t]*[)\]»"”]/.test(after)) {
      before = before.replace(/[([«"“][ \t]*$/, "");
      after = after.replace(/^[ \t]*[)\]»"”]/, "");
    }
  };
  unwrap();
  const colon = /[ \t]*[:：][ \t]*\n?[ \t]*$/.exec(before);
  if (colon) {
    before = before.slice(0, colon.index);
    const label = LABEL.exec(before)?.[0] ?? "";
    if (label.trim().split(/\s+/).length <= LABEL_WORDS) before = before.slice(0, before.length - label.length);
    unwrap();
  }
  before = before.replace(/[ \t]+$/, "");
  after = after.replace(/^[ \t]+/, "");
  const lineStart = () => before === "" || before.endsWith("\n");
  const lineEnd = () => after === "" || after.startsWith("\n");
  // what follows closes a sentence that is already closed, or that went with the link
  if (lineStart() || /[.!?؟…]$/.test(before)) after = after.replace(PUNCT_START, "");
  if (lineEnd() || PUNCT_START.test(after)) before = before.replace(SOFT_END, "");
  if (lineStart() && lineEnd()) {
    // the line held nothing else: it goes, and of the blank lines around it one stays
    before = before.replace(/\n$/, "");
    if (before === "" || (/\n[ \t]*$/.test(before) && /^\n[ \t]*(\n|$)/.test(after))) after = after.replace(/^\n/, "");
    return before + after;
  }
  return before + (lineStart() || lineEnd() || /^[.!،,;؛]/.test(after) ? "" : " ") + after;
}

/**
 * The reminder's text. The company's own text wins (it may use {customer_name} {number} {total} {link}, and {overdue} once the settings
 * accept it); else the app's: with the overdue amount when there is one («نذكّرك بمبلغ X متأخر السداد من رصيدك Y»), else the balance alone.
 * {link} is the statement link; {number} stays the oldest open invoice's number, for the texts written before the statement link. With no
 * link (the limit reached, a member of some branches only) the company's text still goes, without the link and its label (withoutLink): it
 * may say how to pay. The app's no-link text is for a company that has none of its own.
 */
export function reminderMessage(o: {
  template?: string | null;
  texts: { withOverdue: string; balanceOnly: string; noLink: string };
  vars: { customer_name: string; total: string; overdue: string; number: string | null };
  link: string | null;
}): string {
  const vars = { customer_name: o.vars.customer_name, total: o.vars.total, overdue: o.vars.overdue.trim(), number: o.vars.number ?? "" };
  if (!o.link) return renderTemplate(withoutLink(o.template ?? "") || o.texts.noLink, vars);
  const base = o.template?.trim() ? o.template : vars.overdue !== "" ? o.texts.withOverdue : o.texts.balanceOnly;
  return renderTemplate(withLinkPlaceholder(base), { ...vars, link: o.link });
}

/**
 * The statement send's text: the balance as of its date, then the link on a line of its own. A text without a link is the balance alone
 * (a custom period: the link shows the last 90 days up to today, not the period on the screen). The settings refuse {link} in this text;
 * one stored with it loses it with its label, as the link has its own line.
 */
export function statementMessage(o: {
  template?: string | null;
  texts: { balance: string; linkLine: string };
  vars: { customer_name: string; total: string; date: string };
  link: string | null;
}): string {
  const body = renderTemplate(withTotalPlaceholder(withoutLink(o.template ?? "") || o.texts.balance), o.vars);
  return o.link ? `${body.trimEnd()}\n${renderTemplate(o.texts.linkLine, { link: o.link })}` : body;
}

/** The wait the server names (RATE_LIMITED {retry_after} in seconds), in whole minutes, at least one; `fallback` when it names none. */
export function retryMinutes(detail: unknown, fallback = 10): number {
  const s = Number((detail as { retry_after?: unknown } | null | undefined)?.retry_after);
  return Number.isFinite(s) && s > 0 ? Math.max(1, Math.ceil(s / 60)) : fallback;
}

/**
 * The sentence of a failed share_link_create('customer_statement'): the three answers it can give have their own words (NOT_FOUND: the
 * customer is not one he can see; RATE_LIMITED: 30 links per 10 minutes, with the wait; VALIDATION_FAILED: no customer id), any other
 * code the shared errors' (permission, session, subscription…). `t` = the "sales.share" translator, `te` = "errors".
 */
export function statementLinkError(t: ErrorsTranslator, te: ErrorsTranslator, result: ActionResult<unknown>): string {
  if (result.ok) return "";
  if (result.code === "NOT_FOUND") return t("linkError.NOT_FOUND");
  if (result.code === "VALIDATION_FAILED") return t("linkError.VALIDATION_FAILED");
  if (result.code === "RATE_LIMITED") return t("linkError.RATE_LIMITED", { minutes: retryMinutes(result.detail) });
  return errorMessage(te, result) ?? t("failed");
}
