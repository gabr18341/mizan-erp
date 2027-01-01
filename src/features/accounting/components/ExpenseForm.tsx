"use client";

import { draftOf, nextVersion } from "@/lib/actions/recorded-read";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { ontoId, useNegativeCash } from "@/components/NegativeCash";
import { FixLink } from "@/components/ui/FixLink";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Field } from "@/components/ui/Field";
import { SearchSelect } from "@/components/ui/SearchSelect";
import type { DocumentPlace } from "@/lib/branch/document-default";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { usePlace } from "@/lib/hooks/usePlace";
import { useSettledChoice } from "@/lib/hooks/useSettledChoice";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { AccountRow, CashAccountRow } from "@/types/accounting";
import { postExpenseAction } from "../actions";
import { expenseLabel } from "./expense-kinds";
import { andThen } from "@/lib/text/and-then";
import { byName, useNotify } from "@/lib/hooks/useNotify";
import { Form } from "@/components/ui/Form";
import { Alert, ErrorAlert } from "@/components/ui/Alert";

/**
 * «دفعت مصروف» for the merchant: amount, type and cash box (both searchable; the account number and name find a type but are
 * not shown). No accounting words; the expense voucher and its entry are
 * created behind the scenes (voucher_save_draft + voucher_post).
 */
export function ExpenseForm({
  companyId,
  boxes,
  place,
  kinds,
  payrollHint = null,
  listBranch = null,
}: {
  companyId: string;
  boxes: CashAccountRow[];
  /** the document's branch (R42) and the branches' names: the form starts on that branch's own, or on none and says so */
  place: DocumentPlace;
  kinds: AccountRow[];
  /**
   * T005 Task 12 (H20): the company pays employees through a payroll. Choosing «أجور نقدية» (5214) then says to use the payroll for them
   * (never record a salary twice); `href` = the payroll page for a member who may open it, null = the sentence alone.
   */
  payrollHint?: { href: string | null } | null;
  /** the branch the latest expenses under the form are narrowed to: an expense paid from another's box says it is not among them */
  listBranch?: string | null;
}) {
  const t = useTranslations("expense");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const tb = useTranslations("branchScope");
  const ui = useUiMessages();
  const at = usePlace(place);
  const locale = useLocale();
  const router = useRouter();
  const notify = useNotify();
  const cash = useNegativeCash();
  const form = useActionForm(cash.ask(postExpenseAction, ontoId));
  const [draftId, setDraftId] = useState<string | undefined>();
  /** the version of that draft this form holds: a colleague's change after it is refused and said */
  const version = useRef<string | undefined>(undefined);
  const [formKey, setFormKey] = useState(0);
  /** the last one saved is in another branch than the list below shows: why it is not there (R42), as long as that is so */
  const [away, setAway] = useState<{ text: string; branch: string } | null>(null);
  const requestId = useDocumentRequestId();
  const boxOf = useSettledChoice(boxes.find((b) => b.branchId === place.branchId)?.id ?? "");
  const [boxMissing, setBoxMissing] = useState(false);
  const boxId = boxOf.value;
  const [kindId, setKindId] = useState(kinds[0]?.id ?? "");
  const wages = payrollHint !== null && kinds.find((k) => k.id === kindId)?.code === "5214";
  // the amount is in the chosen box's currency: the label says which (a USD box takes dollars)
  const currency = boxes.find((b) => b.id === boxId)?.currency ?? "SDG";

  // C29/C30 (nav N3): the page that adds them for the accountant, who does it for the others
  if (boxes.length === 0) return <Banner tone="warn" action={<FixLink fix={{ id: "cash" }} />}>{t("noBox")}</Banner>;
  if (kinds.length === 0) return <Banner tone="warn" action={<FixLink fix={{ id: "accounts" }} />}>{t("noKinds")}</Banner>;

  function blank() {
    boxOf.reset();
    setDraftId(undefined);
    setFormKey((k) => k + 1);
  }

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    boxOf.settle();
    if (!boxId) return setBoxMissing(true);
    const data = new FormData(e.currentTarget);
    const amount = String(data.get("amount") ?? "");
    const categoryAccountId = String(data.get("kind") ?? "");
    const cashAccountId = String(data.get("box") ?? "");
    const res = await form.submit({
      companyId,
      id: draftId,
      version: draftId ? version.current : undefined,
      // one id for the expense on the screen, whatever is edited: a lost response must not record it twice
      requestId: requestId.get(),
      amount,
      categoryAccountId,
      cashAccountId,
      counterpartyName: String(data.get("counterparty") ?? "").trim() || undefined,
      notes: String(data.get("notes") ?? "").trim() || undefined,
    });
    if (res?.ok) {
      const d = res.data as { number?: string; replayed?: boolean } | null;
      const paidIn = boxes.find((b) => b.id === cashAccountId)?.branchId;
      setAway(paidIn ? { text: t("saved"), branch: paidIn } : null);
      if (d?.replayed) notify.warning(te("recorded.again", { number: d.number ?? "" }), byName(d.number ?? ""), { op: "again" });
      else notify.success(t("saved"), { doc: d?.number ? byName(d.number) : undefined });
      requestId.reset();
      blank();
      router.refresh();
    } else if (res && !res.ok) {
      const d = draftOf(res);
      version.current = nextVersion(res, draftId, version.current);
      if (requestId.refused(res)) { setDraftId(d); router.refresh(); } // the latest expenses under the form show it
      else if (d) setDraftId(d);
    }
  }

  return (
    <Card>
      <Form key={formKey} onSubmit={onSubmit}>
        {away && listBranch && away.branch !== listBranch ? <Alert tone="info"><span data-testid="saved-elsewhere">{andThen(away.text, tb("elsewhere", { branch: place.names[away.branch] ?? "—" }))}</span></Alert> : null}
        <RecordedBefore answer={requestId.earlier} list={listBranch ? `/${companyId}/expense#recent-expenses` : "#recent-expenses"} onNew={() => { requestId.startOver(); blank(); }} />
            {/* this form has no date: the generic PERIOD_CLOSED text ("choose a date") would send the merchant nowhere */}
        <ErrorAlert error={requestId.earlier ? null : form.result && !form.result.ok && form.result.code === "PERIOD_CLOSED" ? t("periodClosed") : form.error} refusal={form.refusal} />
        <Field
          label={`${t("amount")} (${t(`currency.${currency}`)})`}
          name="amount"
          onChange={boxOf.settle}
          inputMode="decimal"
          dir="ltr"
          autoComplete="off"
          required
          error={form.fields.amount}
        />
        <SearchSelect label={t("kind")} name="kind" required value={kindId} onChange={setKindId} messages={ui.select} error={form.fields.categoryAccountId}
          options={kinds.map((k) => ({ value: k.id, label: expenseLabel(k, t, locale), keywords: `${k.code} ${k.nameAr} ${k.nameEn ?? ""}`, ...(k.importBasis ? { group: t("importGroup") } : {}) }))} />
        {wages ? (
          <Banner tone="info" action={payrollHint?.href ? <Button variant="ghost" href={payrollHint.href}>{t("payrollLink")}</Button> : undefined}>
            <span data-testid="expense-payroll-hint">{t("payrollHint")}</span>
          </Banner>
        ) : null}
        <SearchSelect label={t("box")} name="box" required value={boxId} onChange={(v) => { setBoxMissing(false); boxOf.choose(v); }} messages={ui.select}
          onSame={boxOf.choose} placeholder={at.chooseBox} hint={at.boxHint(boxId, boxes)} error={boxMissing && !boxId ? at.chooseBox : form.fields.cashAccountId}
          options={boxes.map((b) => ({ value: b.id, label: at.label(`${b.name}${b.currency !== "SDG" ? ` (${b.currency})` : ""}`, b.branchId) }))} />
        <Field label={`${t("payee")} (${c("optional")})`} name="counterparty" maxLength={200} autoComplete="off" hint={t("payeeHint")} error={form.fields.counterpartyName} />
        <Field label={t("notes")} name="notes" maxLength={500} error={form.fields.notes} />
        <Button variant="primary" type="submit" block disabled={form.pending}>
          {t("submit")}
        </Button>
      </Form>
      {cash.dialog}
    </Card>
  );
}
