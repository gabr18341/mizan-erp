// The WhatsApp texts and the refusals of the two sends that carry a customer's statement link (T7-C): «ذكّر بالدين» on the debts list and
// «أرسل الرصيد» on the statement page. Pure: the components only open the window. Nothing is sent by itself, and nothing here talks to
// WhatsApp's API: the text goes into a wa.me link the user presses send on.
import { errorMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { renderTemplate, withLinkPlaceholder, withTotalPlaceholder } from "@/lib/whatsapp";

const LINK = "{link}";
/** What introduces the link. Any other words before a colon may say how to pay («للسداد بنكك باسم …: {link}»): only the colon goes. */
const LINK_WORD = /كشف|رابط|تفاصيل|statement|link|details/i;
/** …but never these: they say how or to whom to pay («رابط الدفع بنكك محمد أحمد»). */
const PAY_WORD = /دفع|سداد|بنكك|\bpay|\bbank/i;
/** «… اضغط على الرابط»: points at the link, whatever stands before it. */
const PRESS = /(^|[\s*_~`])(?:(?:اضغط|انقر|افتح)(?:\s+على)?(?:\s+هذا)?\s+(?:الرابط|هنا)(?:\s+(?:التالي|أدناه))?|(?:click|tap|press|open)(?:\s+on)?(?:\s+(?:the|this))?\s+(?:link|here)(?:\s+below)?)\s*$/i;
/** Longer than this it is a sentence of the company's, not a label. */
const LABEL_WORDS = 5;
/** A label reaches back to the last punctuation, bracket, bold mark, line, placeholder or DIGIT (of any script): no figure is ever cut. */
const LABEL = /[^\n.!?؟…؛;:،,|–—\-()[\]{}«»"“”*_~`\p{N}]*$/u;
/** «… وكشف حسابك»: what stands before the «and» is the company's own sentence. */
const AND_LABEL = /(?:^|\s)(?:و(?=ال?(?:كشف|رابط)|كشف|رابط)|and\s).*$/i;
const SOFT_END = /[ \t]*[،,;؛|–—•-]+$/;
const PUNCT_START = /^[.!،,;؛|–—-]+[ \t]*/;

/**
 * A company text that is sent without a link (T007c): `{link}` goes, with the label that introduces it («كشف حسابك: {link}», the label on
 * a line above too), the brackets or WhatsApp marks (* _ ~ `) that held it alone, the separator left hanging and the line left empty.
 * Everything else stays word for word: the text may hold the company's payment details. "" when nothing else was in it.
 */
export function withoutLink(template: string): string {
  let s = template.replace(/\r\n?/g, "\n");
  for (let i = s.indexOf(LINK); i >= 0; i = s.indexOf(LINK)) s = cutLink(s.slice(0, i), s.slice(i + LINK.length));
  return s.trim();
}

/** `before` without the label and colon at its end; as it is when it ends neither in a colon nor in «اضغط الرابط». */
function cutLabel(before: string): string {
  // «كشف حسابك: », «*كشف حسابك:* » and «*كشف حسابك*: », with any line breaks after
  const end = /([*_~`]*)[ \t]*[:：]([*_~`]*)\s*$/.exec(before) ?? /([*_~`]*)()\s*$/.exec(before);
  if (!end || (!/[:：]/.test(end[0]) && !PRESS.test(before.slice(0, end.index)))) return before;
  const head = before.slice(0, end.index).replace(PRESS, (_, lead: string) => lead.trim());
  const marks = end[1] + end[2];
  const clause = LABEL.exec(head)?.[0] ?? "";
  const label = AND_LABEL.exec(clause)?.[0] ?? clause;
  if (label.trim() !== "" && (!LINK_WORD.test(label) || PAY_WORD.test(label) || label.trim().split(/\s+/).length > LABEL_WORDS)) return head + marks;
  const rest = head.slice(0, head.length - label.length);
  if (marks === "") return rest;
  const open = [...marks].reverse().join("");
  return rest.endsWith(open) ? rest.slice(0, rest.length - open.length) : rest.trimEnd() + marks;
}

function cutLink(before: string, after: string): string {
  const unwrap = () => {
    for (;;) {
      if (/[([«"“][ \t]*$/.test(before) && /^[ \t]*[)\]»"”]/.test(after)) {
        before = before.replace(/[([«"“][ \t]*$/, "");
        after = after.replace(/^[ \t]*[)\]»"”]/, "");
      } else if (/[*_~`]$/.test(before) && after[0] === before.at(-1)) {
        before = before.slice(0, -1);
        after = after.slice(1);
      } else return;
    }
  };
  unwrap();
  before = cutLabel(before);
  unwrap();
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
  if (!o.link) {
    // a text that says nothing without the link («{overdue}» with nothing overdue) is the app's; one that names no balance gets it, as the
    // statement send does (the settings ask a reminder for {link}, not for {total})
    const own = withoutLink(o.template ?? "");
    return renderTemplate(own, vars).trim() === "" ? renderTemplate(o.texts.noLink, vars) : renderTemplate(withTotalPlaceholder(own), vars).trim();
  }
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
