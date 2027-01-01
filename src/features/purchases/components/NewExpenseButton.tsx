"use client";

// «سجّل مصروفًا» of the report (T013 PR 4b). The form is fetched at the first press; the request's id and the word of a lost answer are here, in the page's first load.
import { useTranslations } from "next-intl";
import { useState } from "react";
import { Button } from "@/components/ui/Button";
import { Row } from "@/components/ui/layout";
import { lazyRetry } from "@/components/ui/lazy-retry";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { MaybeRecorded, useClaimRequests } from "./KeptRequests";

const NewExpense = lazyRetry(() => import("./NewExpense").then((m) => m.NewExpenseDialog));

export function NewExpenseButton({ companyId, branchId, userId, may }: { companyId: string; /** where a supplier's bill is recorded */ branchId: string; userId: string | null; may: { pay: boolean; rate: boolean } }) {
  const t = useTranslations("purchases.newExpense");
  const { refresh, settling } = useSettledRefresh();
  const requests = useClaimRequests(userId ? { companyId, invoiceId: "-", claimId: null, what: "expenseNew", userId } : null);
  const [open, setOpen] = useState(false);
  const [asked, setAsked] = useState(false);
  const [round, setRound] = useState(0);
  return (
    <>
      <Row><Button icon="plus" pending={settling} onClick={() => { setAsked(true); setOpen(true); }}>{t("submit")}</Button></Row>
      <MaybeRecorded distribution closed="lostExpense" requests={requests} open={open} shown onForget={requests.forget} />
      {asked ? <NewExpense key={round} at={{ companyId, branchId, may }} requests={requests} open={open} onClose={() => setOpen(false)} onAfresh={() => { setRound(round + 1); setAsked(false); }} onDone={refresh} /> : null}
    </>
  );
}
