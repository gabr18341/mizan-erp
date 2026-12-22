"use client";

import { useTranslations } from "next-intl";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Actions, Row } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { openRateDialog } from "@/lib/nav/rate-dialog";
import { withReturn } from "@/lib/nav/return-path";
import { collectHref, customerHref } from "./customer-links";
import type { creditRefusal } from "./sale-model";
import { carryBranch } from "@/lib/branch/current-branch";

// The sale form's "fix it there" actions (nav round N1, principles 1 and 2), shown only when a refusal or a missing prerequisite asks for
// them: the form loads this module lazily, so its first load stays inside the bundle budget. Every link comes back to `back` (the same
// draft, or the form with the customer chosen); a member who may not fix it is told who can.

/** The actions of a credit refusal (review I1): collect only when he owes or is overdue; pay part now when cutting the credit would pass
 *  (this sale alone is over, or room remains: payPartHelps). */
export function CreditFix({ companyId, customerId, back, credit, canCollect, canManageCustomers, onPayPart, onApproval }: {
  companyId: string; customerId: string; back: string; credit: ReturnType<typeof creditRefusal> & { payPart?: boolean };
  canCollect: boolean; canManageCustomers: boolean;
  /** «ادفع الباقي الآن» (the form cuts its credit payment to what the limit allows); absent = no credit payment to cut */
  onPayPart?: () => void;
  /** «اطلب موافقة مشرف»: opens the manager's PIN dialog (nav N1 re-review N5: never opened over these ways on its own) */
  onApproval?: () => void;
}) {
  const t = useTranslations("sales.sale");
  const who = [credit.collect && !canCollect ? t("creditWhoCollect") : null, !canManageCustomers ? t("creditWhoLimit") : null].filter(Boolean).join(" ");
  return (
    <Actions>
      {credit.collect && canCollect ? <Button variant="ghost" icon="cash" href={carryBranch(collectHref(companyId, customerId, back), back.split("?")[1] ?? "")}>{t("collectFrom")}</Button> : null}
      {(credit.alone || credit.payPart) && onPayPart ? <Button type="button" variant="ghost" icon="cash" onClick={onPayPart}>{t("payPartNow")}</Button> : null}
      {canManageCustomers ? <Button variant="ghost" icon="user" href={customerHref(companyId, customerId, { back, focus: "creditLimit" })}>{t("editCreditLimit")}</Button> : null}
      {onApproval ? <Button type="button" variant="ghost" icon="shield" onClick={onApproval}>{t("askApproval")}</Button> : null}
      {who ? <Text variant="meta">{who}</Text> : null}
    </Actions>
  );
}

/**
 * What the chosen customer needs before his sale can post (review M8, C23): a dollar customer needs today's dollar rate (the shell's
 * rate dialog) and, for cash or Bankak, a dollar box in the branch; a customer not open to the invoice's branch needs the branch added.
 */
export function CustomerSetupFix({ companyId, customerId, back, need, canRates, canAccounts, canManageCustomers }: {
  companyId: string; customerId: string; back: string; need: "usdRate" | "usdBox" | "branches";
  canRates: boolean; canAccounts: boolean; canManageCustomers: boolean;
}) {
  const t = useTranslations("sales.sale");
  if (need === "usdRate") {
    return (
      <Alert tone="warning" action={canRates ? <Button type="button" variant="ghost" onClick={openRateDialog}>{t("enterRate")}</Button> : undefined}>
        {t("usdCustomerNoRate")}{canRates ? "" : ` ${t("rateWho")}`}
      </Alert>
    );
  }
  if (need === "usdBox") {
    return (
      <Alert tone="warning" action={canAccounts ? <Button variant="ghost" href={withReturn(`/${companyId}/accounting/cash`, back)}>{t("addUsdBox")}</Button> : undefined}>
        {t("usdCustomerNoBox")}{canAccounts ? "" : ` ${t("boxWho")}`}
      </Alert>
    );
  }
  return canManageCustomers
    ? <Row><Button variant="ghost" icon="user" href={customerHref(companyId, customerId, { back, focus: "branches" })}>{t("openCustomerBranches")}</Button></Row>
    : <Text variant="meta">{t("branchesWho")}</Text>;
}
