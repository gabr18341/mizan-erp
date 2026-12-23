"use client";

import { useTranslations } from "next-intl";
import { useEffect, useState } from "react";
import { Alert } from "@/components/ui/Alert";
import type { Currency } from "@/types/purchases";
import { supplierDebtsAction } from "../actions";
import { supplierCredit } from "../supplier-credit";
import { money } from "./format";

/**
 * On a purchase on credit whose posting takes what we owe the supplier past the credit he gives (T009): said before the post, which stays possible. Shown
 * to who may read what we owe (the aging's own rights; the RPC decides). A failed read says nothing: it is a hint, not a check.
 */
export function SupplierCreditNotice({ companyId, supplierId, limit, currency, adding }: { companyId: string; supplierId: string; limit: string; currency: Currency; adding: bigint }) {
  const t = useTranslations("purchases.suppliers");
  const [debt, setDebt] = useState<{ owed: string; part: boolean } | null>(null);
  useEffect(() => {
    let live = true;
    supplierDebtsAction({ companyId, supplierId })
      .then((res) => { if (live && res.ok) setDebt({ owed: String(res.data.row?.balance ?? 0), part: res.data.branchScoped }); })
      .catch(() => undefined);
    return () => { live = false; };
  }, [companyId, supplierId]);
  const credit = debt && adding > BigInt(0) ? supplierCredit(limit, debt.owed, adding) : null;
  if (!credit?.over) return null;
  return (
    <Alert tone="warning">
      <span data-testid="supplier-over-limit">{t("creditOver", { limit: money(credit.limit, currency), after: money(credit.used, currency) })}{debt?.part ? ` ${t("creditPart")}` : ""}</span>
    </Alert>
  );
}
