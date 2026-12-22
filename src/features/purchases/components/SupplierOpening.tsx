"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { FixLink } from "@/components/ui/FixLink";
import { Form } from "@/components/ui/Form";
import { CellInput, Select } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { isRequestConflict, useRequestId } from "@/lib/hooks/useRequestId";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { Currency, SupplierOpening as Opening } from "@/types/purchases";
import { setSupplierOpeningAction, undoSupplierOpeningAction } from "../actions";
import { NO_PURCHASE_ERRORS, purchaseErrorsOf } from "./purchase-errors";
import type { PurchaseErrors } from "./purchase-errors";
import { day, money } from "./format";

type Line = { key: number; amount: string; dueDate: string; reference: string };
let seq = 0;
const empty = (): Line => ({ key: ++seq, amount: "", dueDate: "", reference: "" });

/**
 * «الرصيد الافتتاحي» of a supplier (20270120000002 E): what we owed him before Mizan, one line per old invoice or one total, posted once
 * (supplier_opening_set, accounting.opening). A line without a due date is due after his payment terms (q1). An advance we paid him
 * (a negative amount) is not taken yet and the server says so. The owner may undo an opening nothing was paid against.
 */
export function SupplierOpening({ companyId, supplier, opening, canSet, isOwner, branches, defaultBranchId }: {
  companyId: string; supplier: { id: string; currency: Currency; isActive: boolean }; opening: Opening | null; canSet: boolean; isOwner: boolean;
  branches: { id: string; name: string }[];
  /** R42: the branch his balance is entered in until another is chosen */
  defaultBranchId: string | null;
}) {
  const t = useTranslations("purchases.opening");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const ui = useUiMessages();
  const router = useRouter();
  const ids = useRequestId();
  const busy = useRef(false);
  const [lines, setLines] = useState<Line[]>([empty()]);
  const [picked, setBranchId] = useState<string | null>(null);
  const branchId = picked ?? defaultBranchId ?? "";
  const [errors, setErrors] = useState<PurchaseErrors>(NO_PURCHASE_ERRORS);
  const [pending, setPending] = useState(false);
  const [undoOpen, setUndoOpen] = useState(false);
  const [reason, setReason] = useState("");
  const live = opening?.status === "posted" ? opening : null;
  const cur = supplier.currency;

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy.current) return;
    const sent = lines.filter((l) => l.amount.trim() !== "");
    if (sent.length === 0) return setErrors({ ...NO_PURCHASE_ERRORS, form: t("noLines") });
    const body = { supplierId: supplier.id, ...(branches.length > 1 && branchId ? { branchId } : {}),
      lines: sent.map((l) => ({ amount: l.amount.trim(), ...(l.dueDate ? { dueDate: l.dueDate } : {}), ...(l.reference.trim() ? { reference: l.reference.trim() } : {}) })) };
    busy.current = true;
    setPending(true);
    let stale = false;
    const res = await setSupplierOpeningAction({ companyId, ...body, requestId: ids.forAttempt(JSON.stringify(body)) }).catch((err: unknown) => { stale = isStaleActionError(err); return undefined; });
    busy.current = false;
    setPending(false);
    if (res?.ok) { ids.reset(); setLines([empty()]); router.refresh(); return; }
    if (isRequestConflict(res)) ids.reset();
    setErrors(res ? purchaseErrorsOf(tp, te, res, { currency: cur }) : { ...NO_PURCHASE_ERRORS, form: te(stale ? "staleVersion" : "network") });
  }
  async function undo() {
    if (!live || busy.current) return;
    busy.current = true;
    setPending(true);
    const res = await undoSupplierOpeningAction({ companyId, openingId: live.id, reason: reason.trim() }).catch(() => undefined);
    busy.current = false;
    setPending(false);
    setUndoOpen(false);
    if (res?.ok) { router.refresh(); return; }
    setErrors(res ? purchaseErrorsOf(tp, te, res, { currency: cur }) : { ...NO_PURCHASE_ERRORS, form: te("network") });
  }

  return (
    <Card>
      <Stack>
        <Heading>{t("title")}</Heading>
        {errors.form ? <Alert tone="error" action={<FixLink refusal={errors.refusal} />}>{errors.form}</Alert> : null}
        {live ? (
          <Stack>
            <Text testId="supplier-opening">{t("posted", { amount: money(live.amount, live.currency), date: day(live.entryDate) })}</Text>
            <DataTable label={t("title")} rows={live.lines} rowKey={(l) => String(l.lineNo)} columns={[
              { key: "ref", header: t("reference"), kind: "name", cell: (l) => l.reference ?? "—" },
              { key: "due", header: t("due"), cell: (l) => (l.dueDate ? <bdi dir="ltr">{day(l.dueDate)}</bdi> : t("dueTerms")) },
              { key: "amount", header: t("amount", { currency: live.currency }), kind: "num", cell: (l) => <bdi dir="ltr">{money(l.amount, live.currency)}</bdi> },
            ]} />
            {isOwner ? <Actions><Button variant="danger" onClick={() => setUndoOpen(true)}>{t("undo")}</Button></Actions> : null}
          </Stack>
        ) : !canSet ? <Text variant="meta">{t("who")}</Text> : !supplier.isActive ? <Text variant="meta">{t("inactive")}</Text> : (
          <Form onSubmit={submit}>
            <Text variant="meta">{t("intro", { currency: cur })}</Text>
            {branches.length > 1 ? <Select label={t("branch")} value={branchId} onChange={(e) => setBranchId(e.target.value)} options={branches.map((b) => ({ value: b.id, label: b.name }))} /> : null}
            <DataTable label={t("title")} rows={lines} rowKey={(l) => String(l.key)} editable gridFrom="md" rowError={(l) => errors.lines[lines.indexOf(l) + 1]} errorSummary={ui.tableErrors} columns={[
              { key: "amount", header: t("amount", { currency: cur }), kind: "num", size: "m", cell: (l) => <CellInput label={t("amount", { currency: cur })} value={l.amount} inputMode="decimal" dir="ltr"
                onChange={(e) => setLines((ls) => ls.map((x) => (x.key === l.key ? { ...x, amount: e.target.value } : x)))} /> },
              { key: "due", header: t("due"), size: "date", cell: (l) => <CellInput label={t("due")} type="date" value={l.dueDate} dir="ltr"
                onChange={(e) => setLines((ls) => ls.map((x) => (x.key === l.key ? { ...x, dueDate: e.target.value } : x)))} /> },
              { key: "ref", header: t("reference"), size: "m", cell: (l) => <CellInput label={t("reference")} value={l.reference} maxLength={60}
                onChange={(e) => setLines((ls) => ls.map((x) => (x.key === l.key ? { ...x, reference: e.target.value } : x)))} /> },
            ]} />
            <Actions>
              <Button type="button" variant="ghost" icon="plus" onClick={() => setLines((ls) => [...ls, empty()])}>{t("addLine")}</Button>
              <Button variant="primary" type="submit" pending={pending}>{t("save")}</Button>
            </Actions>
            <Text variant="meta">{t("dueHint")}</Text>
          </Form>
        )}
      </Stack>
      <ConfirmDialog open={undoOpen} tone="danger" title={t("undoTitle")} description={t("undoWarning")} onClose={() => setUndoOpen(false)} onConfirm={() => void undo()}
        confirmLabel={t("undo")} cancelLabel={c("cancel")} pending={pending} reason={{ label: t("undoReason"), value: reason, onChange: setReason, required: true }}>
        <Text>{t("undoDetail")}</Text>
      </ConfirmDialog>
    </Card>
  );
}
