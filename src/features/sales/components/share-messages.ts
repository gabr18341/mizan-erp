// The WhatsApp texts and the refusals of the two sends that carry a customer's statement link (T7-C): «ذكّر بالدين» on the debts list and
// «أرسل الرصيد» on the statement page. Pure: the components only open the window. Nothing is sent by itself, and nothing here talks to
// WhatsApp's API: the text goes into a wa.me link the user presses send on.
import { errorMessage } from "@/lib/actions/error-message";
import type { ErrorsTranslator } from "@/lib/actions/error-message";
import type { ActionResult } from "@/lib/actions/result";
import { renderTemplate, withLinkPlaceholder, withTotalPlaceholder } from "@/lib/whatsapp";

/**
 * The reminder's text. The company's own text wins (it may use {customer_name} {number} {total} {link}, and {overdue} once the settings
 * accept it); else the app's: with the overdue amount when there is one («نذكّرك بمبلغ X متأخر السداد من رصيدك Y»), else the balance alone.
 * {link} is the statement link; {number} stays the oldest open invoice's number, for the texts written before the statement link. A
 * missing link leaves the text without one (never an empty «{link}»).
 */
export function reminderMessage(o: {
  template?: string | null;
  texts: { withOverdue: string; balanceOnly: string; noLink: string };
  vars: { customer_name: string; total: string; overdue: string; number: string | null };
  link: string | null;
}): string {
  const vars = { customer_name: o.vars.customer_name, total: o.vars.total, overdue: o.vars.overdue.trim(), number: o.vars.number ?? "" };
  if (!o.link) return renderTemplate(o.texts.noLink, vars);
  const base = o.template?.trim() ? o.template : vars.overdue !== "" ? o.texts.withOverdue : o.texts.balanceOnly;
  return renderTemplate(withLinkPlaceholder(base), { ...vars, link: o.link });
}

/**
 * The statement send's text: the balance as of its date, then the link on a line of its own. A text without a link is the balance alone
 * (a custom period: the link shows the last 90 days up to today, not the period on the screen).
 */
export function statementMessage(o: {
  template?: string | null;
  texts: { balance: string; linkLine: string };
  vars: { customer_name: string; total: string; date: string };
  link: string | null;
}): string {
  const body = renderTemplate(withTotalPlaceholder(o.template?.trim() ? o.template : o.texts.balance), o.vars);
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
