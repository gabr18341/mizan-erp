// Where a sales screen sends the user to fix a customer's data, and back (nav round N1, principles 1 and 2). Pure.
import { carryBranch } from "@/lib/branch/current-branch";
import { withReturn } from "@/lib/nav/return-path";

/** The page left has the shell's branch in its address (`back`): the page opened gets it too. */
const searchOf = (back?: string | null) => back?.split("?")[1] ?? "";

/** The customer's page (edit form); `focus` names the field to put the cursor in, `back` is where saving returns to. */
export function customerHref(companyId: string, customerId: string, opts: { back?: string | null; focus?: "phone" | "creditLimit" | "branches" } = {}): string {
  return carryBranch(withReturn(`/${companyId}/sales/customers/${customerId}`, opts.back, opts.focus ? { focus: opts.focus } : {}), searchOf(opts.back));
}

/** «حصّل من العميل»: the collect form with the customer chosen, returning to `back` after. */
export function collectHref(companyId: string, customerId: string, back?: string | null): string {
  return carryBranch(withReturn(`/${companyId}/sales/collect`, back, { customer: customerId }), searchOf(back));
}

/**
 * What a WhatsApp button offers when the customer's phone is missing or wrong:
 * - edit: «أضف رقم الهاتف» / «صحّح رقم الهاتف» to the customer's page, cursor on the phone, back here after saving;
 * - cash: the cash customer keeps no phone (a phone is saved for a named customer only): nothing to click;
 * - none: the member may not edit customers: the hint says who can.
 */
export type PhoneFix = { kind: "edit"; href: string } | { kind: "cash" } | { kind: "none" };

export function phoneFix(companyId: string, customer: { id: string; isCash: boolean }, canManage: boolean, back: string | null): PhoneFix {
  if (customer.isCash) return { kind: "cash" };
  if (!canManage) return { kind: "none" };
  return { kind: "edit", href: customerHref(companyId, customer.id, { back, focus: "phone" }) };
}
