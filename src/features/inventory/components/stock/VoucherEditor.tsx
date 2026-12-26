"use client";

import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useLocale, useTranslations } from "next-intl";
import { carryReturn } from "@/lib/nav/carry-return";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { hasEdits } from "@/components/ui/leave-guard-model";
import { usePlace } from "@/lib/hooks/usePlace";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { useRouter } from "next/navigation";
import { useRef, useState, useTransition } from "react";
import type { FormEvent } from "react";
import { FixLink } from "@/components/ui/FixLink";
import { Alert, ErrorAlert, WarningAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { Select, Textarea } from "@/components/ui/inputs";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Columns, Row, StickyBar, Stack } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import { usePendingStall } from "@/components/ui/use-pending-stall";
import type { DocumentPlace } from "@/lib/branch/document-default";
import { carryBranch } from "@/lib/branch/current-branch";
import type { VoucherDirection, VoucherReason } from "@/types/voucher";
import type { WarehouseOption } from "@/types/stock";
import { saveVoucherAction } from "../../actions";
import { DocDateField, useDefaultDay } from "./DocDateField";
import { DocLinesEditor } from "./DocLinesEditor";
import type { EditorLine } from "./DocLinesEditor";
import { recordedIn } from "@/lib/actions/recorded-read";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { isConflict, NO_ERRORS, previewSaved, useIntentKey, useSavedBefore } from "./doc-client";
import { docDatePayload, withoutDateError } from "./doc-date";
import { useDateRefusal, useOwnSave, useReportDraft } from "./draft-scope-ctx";
import type { LineProblem } from "./stock-model";
import { nameOf } from "./stock-format";
import { useVoucherErrors } from "./voucher-client";
import type { VoucherErrors } from "./voucher-client";
import { costColumnShown, voucherLinePayloads, voucherPath, voucherSignature } from "./voucher-model";
import type { VoucherCostLabels } from "./voucher-model";

/** `docDate`: the stored document date, "" for a draft without one (the field then fills itself with today and nothing is sent for it) */
export type VoucherDraftValues = { id?: string; warehouseId: string; reasonId: string; note: string; docDate: string; lines: EditorLine[] };

/**
 * A voucher draft (stock_voucher_save_draft), one editor for both directions: warehouse, reason (the active reasons of the direction),
 * the voucher date (today by default, a past day allowed, O32), note and lines. A draft moves nothing; stock, cost and the reason's account are judged when it is posted. The unit-cost column of a
 * receipt exists only for a member who holds inventory.cost.view (`costVisible`): without it no cost is rendered, read or sent.
 */
function VoucherEditorBody({ companyId, today, direction, warehouses, reasons, fractions, branchNames, place, initial, canSave, costVisible, costLabels, preview }: {
  companyId: string;
  /** a NEW document: the branch it starts in (R42); an edited draft has its own warehouse */
  place?: DocumentPlace;
  /** The company's day as the server computed it for this render (never the device's clock). */
  today: string; direction: VoucherDirection; warehouses: WarehouseOption[]; reasons: VoucherReason[]; fractions: Record<string, boolean>; branchNames: Record<string, string>;
  initial: VoucherDraftValues; canSave: boolean; costVisible: boolean; costLabels?: VoucherCostLabels;
  /** Design previews: problems / errors to show at once, `saveAs` answers a save «saved» instead of calling the server. */
  preview?: { problems?: Record<string, LineProblem>; errors?: VoucherErrors; saveAs?: string; stallMs?: number };
}) {
  const t = useTranslations("inventory.stock.vouchers");
  const tc = useTranslations("inventory.stock.common");
  const savedBefore = useSavedBefore();
  const ui = useUiMessages();
  const at = usePlace(place);
  const locale = useLocale();
  const router = useRouter();
  const notify = useNotify();
  const voucherErrors = useVoucherErrors({ costVisible, today });
  const intent = useIntentKey();
  const formCreated = useFormCreated();
  // a NEW document's warehouse follows the shell (null: Next keeps this page alive) until an edit of any field settles it, as in the money forms
  const [state, setState] = useState(() => ({ ...initial, warehouseId: initial.id ? initial.warehouseId : null as string | null }));
  const v = { ...state, warehouseId: state.warehouseId ?? initial.warehouseId };
  const setV = (update: (cur: typeof v) => typeof v) => setState((cur) => update({ ...cur, warehouseId: cur.warehouseId ?? v.warehouseId }));
  const trackDay = useDefaultDay(today, v.docDate, (docDate) => setState((cur) => ({ ...cur, docDate })));
  const [problems, setProblems] = useState<Record<string, LineProblem>>(preview?.problems ?? {});
  const [errors, setErrors] = useErrorState<VoucherErrors>(preview?.errors ?? NO_ERRORS);
  const [pending, setPending] = useState(false);
  // a NEW document that the server confirmed: it is saved even if the re-read that moves the page stalls, so leaving asks nothing (n1)
  const [created, setCreated] = useState(false);
  const [rereading, startReread] = useTransition();
  const rereadStalled = usePendingStall(rereading, undefined, preview?.stallMs);
  const busy = pending || (rereading && !rereadStalled);
  const pickerRef = useRef<HTMLInputElement>(null);
  const own = useOwnSave(busy, pickerRef);
  const wh = warehouses.find((w) => w.id === v.warehouseId);
  const reason = reasons.find((r) => r.id === v.reasonId);
  const refusal = useDateRefusal();
  const sigOpts = { direction, costVisible, today };
  const savedSig = voucherSignature(initial, initial.lines, sigOpts);
  useReportDraft(initial.id ? voucherSignature(v, v.lines, sigOpts) : savedSig, savedSig);
  const reasonName = (r: VoucherReason) => (locale === "en" && r.nameEn ? r.nameEn : r.nameAr);
  const ctxOf = () => ({ itemNames: Object.fromEntries(v.lines.map((l) => [l.itemId, l.itemLabel])), lines: v.lines.map((l) => ({ itemId: l.itemId, batchId: l.batchId })) });

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy) return;
    own.clear();
    const payload = voucherLinePayloads(v.lines, sigOpts);
    // an empty or unfinished date is refused by the field itself (it shows its problem when the form is submitted)
    if (v.docDate === "") return;
    if (!payload.ok) { setProblems(payload.problems); return; }
    if (!v.warehouseId) { setErrors({ ...NO_ERRORS, fields: { warehouse_id: at.chooseWarehouse } }); return; }
    setProblems({});
    setPending(true);
    try {
      const res = await (preview?.saveAs ? previewSaved({ id: v.id ?? "", number: preview.saveAs }) : saveVoucherAction({
        companyId, id: v.id, requestId: v.id ? undefined : intent.get(), direction, warehouseId: v.warehouseId, reasonId: v.reasonId, note: v.note, docDate: docDatePayload(v.docDate, today), lines: payload.lines,
      })).catch(() => undefined);
      if (!res) { setErrors(voucherErrors(undefined, ctxOf())); return; }
      if (!res.ok) {
        if (isConflict(res)) intent.reset();
        if (recordedIn(res)?.status === "cancelled") { setErrors({ ...NO_ERRORS, form: savedBefore(res) }); return; }
        const plan = voucherErrors(res, ctxOf());
        setErrors(plan);
        // a voucher posted or cancelled meanwhile: nothing to scold, the page is read again
        if (plan.quiet) startReread(() => router.refresh());
        return;
      }
      setErrors(NO_ERRORS);
      intent.reset();
      const d = res.data as { id: string; number: string };
      if (v.id) { own.saved(t("saved", { number: d.number })); startReread(() => router.refresh()); }
      else { setCreated(true); formCreated(); notify.success(t("saved", { number: d.number })); startReread(() => router.push(carryReturn(carryBranch(`/${companyId}/inventory/${voucherPath(direction)}/${d.id}`, window.location.search), window.location.search))); }
    } finally {
      setPending(false);
    }
  }

  // C11 (nav N3): the warehouses page, or who adds one
  if (warehouses.length === 0) return <Alert tone="warning" action={<FixLink fix={{ id: "warehouses" }} />}>{tc("noWarehouse")}</Alert>;
  const unusable = reason && reason.isActive && !reason.usable;
  return (
    <Form onSubmit={submit}>
      {/* a NEW document has no DraftScope: it warns by itself once anything differs from the blank form (the stored draft's scope does it for edited drafts) */}
      <LeaveGuard when={!initial.id && !created && hasEdits(voucherSignature(v, v.lines, sigOpts), savedSig, busy)} messages={ui.leave} />
      <Card>
        <Stack>
          <Columns>
            <SearchSelect label={tc("warehouse")} messages={ui.select} onSame={() => setV((cur) => cur)} value={v.warehouseId} disabled={!canSave || busy} error={errors.fields.warehouse_id} placeholder={at.chooseWarehouse} hint={at.warehouseHint(v.warehouseId, warehouses)} onChange={(id) => setV((cur) => ({ ...cur, warehouseId: id }))}
              options={warehouses.map((w) => ({ value: w.id, label: `${nameOf(w, locale)} — ${branchNames[w.branchId] ?? ""}` }))} />
            <Select label={t("reason")} value={v.reasonId} disabled={!canSave || busy} error={errors.fields.reason_id} onChange={(e) => setV((cur) => ({ ...cur, reasonId: e.target.value }))}>
              {v.reasonId === "" ? <option value="">{t("chooseReason")}</option> : null}
              {reasons.map((r) => (
                <option key={r.id} value={r.id}>{reasonName(r)}{!r.isActive ? ` — ${t("reasonInactive")}` : !r.usable ? ` — ${t("reasonUnusable")}` : ""}</option>
              ))}
            </Select>
          </Columns>
          {reasons.filter((r) => r.isActive).length === 0 ? <Alert tone="warning" action={<FixLink fix={{ id: "reasons" }} />}>{t("noReasons")}</Alert> : null}
          {unusable ? <Alert tone="warning" action={<FixLink fix={{ id: "reasons" }} />}>{t("reasonUnusableHint")}</Alert> : null}
          <DocDateField label={t("docDate")} value={v.docDate} today={today} onChange={(docDate) => { trackDay(v.docDate, docDate); setV((cur) => ({ ...cur, docDate })); setErrors(withoutDateError); refusal.clear(); }} disabled={!canSave || busy} error={errors.fields.doc_date ?? refusal.text} />
          <Textarea label={tc("docNote")} value={v.note} maxLength={400} rows={2} disabled={!canSave || busy} error={errors.fields.note}
            onChange={(e) => setV((cur) => ({ ...cur, note: e.target.value }))} />
          <Text variant="meta">{t("postingDay")}</Text>
        </Stack>
      </Card>
      <Card>
        <Stack>
          <Heading>{tc("lines")}</Heading>
          <DocLinesEditor companyId={companyId} branchId={wh?.branchId ?? null} warehouseId={v.warehouseId} fractions={fractions} lines={v.lines}
            voucher={{ direction, costVisible: costColumnShown(direction, costVisible), costLabels }}
            onChange={(update) => setV((cur) => ({ ...cur, lines: update(cur.lines) }))} problems={problems} serverErrors={Object.fromEntries(Object.entries(errors.lines).map(([n, m]) => [Number(n), m]))}
            disabled={!canSave || busy} label={tc("lines")} pickerRef={pickerRef} />
        </Stack>
      </Card>
      <ErrorAlert error={errors.form} refusal={errors.refusal} />
      {errors.quiet ? <WarningAlert>{t("changedMeanwhile")}</WarningAlert> : null}
      {rereadStalled ? <WarningAlert action={<Button variant="ghost" onClick={() => window.location.reload()}>{tc("reload")}</Button>}>{tc("rereadStalled")}</WarningAlert> : null}
      {canSave ? (
        <StickyBar>
          <Row><Button variant="primary" type="submit" pending={busy} pendingLabel={t("saving")} disabled={v.lines.length === 0 || v.reasonId === ""}>{t("save")}</Button></Row>
        </StickyBar>
      ) : null}
    </Form>
  );
}

/** VoucherEditor that opens empty on the next visit after a successful create (FreshForm, T007 T7-F). A NEW document only («إذن جديد»): an edited draft (initial.id) or a refused save keeps its lines. */
export function VoucherEditor(props: Parameters<typeof VoucherEditorBody>[0]) {
  return <FreshForm><VoucherEditorBody {...props} /></FreshForm>;
}
