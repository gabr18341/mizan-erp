"use client";

import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useLocale, useTranslations } from "next-intl";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { hasEdits } from "@/components/ui/leave-guard-model";
import { usePlace } from "@/lib/hooks/usePlace";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { useRouter } from "next/navigation";
import { useRef, useState, useTransition } from "react";
import { usePendingStall } from "@/components/ui/use-pending-stall";
import type { FormEvent } from "react";
import { FixLink } from "@/components/ui/FixLink";
import { Alert, ErrorAlert, WarningAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Form } from "@/components/ui/Form";
import { Select, Textarea } from "@/components/ui/inputs";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Columns, Row, StickyBar, Stack } from "@/components/ui/layout";
import { Heading } from "@/components/ui/text";
import type { DocumentPlace } from "@/lib/branch/document-default";
import { carryBranch } from "@/lib/branch/current-branch";
import type { AdjustmentReason, WarehouseOption } from "@/types/stock";
import { ADJUSTMENT_REASONS } from "@/types/stock";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { saveAdjustmentAction } from "../../actions";
import { DocDateField, useDefaultDay } from "./DocDateField";
import { DocLinesEditor } from "./DocLinesEditor";
import type { EditorLine } from "./DocLinesEditor";
import { isConflict, NO_ERRORS, previewSaved, useDocErrors, useIntentKey, useSavedBefore } from "./doc-client";
import type { DocErrors } from "./doc-client";
import { docDatePayload, withoutDateError } from "./doc-date";
import { docSignature, linePayloads, writeOffHead } from "./stock-model";
import { useDateRefusal, useOwnSave, useReportDraft } from "./draft-scope-ctx";
import type { LineProblem } from "./stock-model";
import { nameOf } from "./stock-format";

/** `docDate`: the stored document date, "" for a draft without one (the field then fills itself with today and nothing is sent for it) */
export type WriteOffDraftValues = { id?: string; warehouseId: string; reason: AdjustmentReason; note: string; docDate: string; lines: EditorLine[] };

/**
 * A write-off draft (stock_adjustment_save_draft): warehouse, reason (a line may have its own), the write-off date (today by default, a past
 * day allowed, O32), note, lines. A draft moves nothing and
 * stock is not checked until it is carried out. Each save that changes the content makes a new version (an approval covers one version).
 */
function WriteOffEditorBody({ companyId, today, warehouses, fractions, branchNames, place, initial, canSave, preview }: {
  companyId: string;
  /** a NEW document: the branch it starts in (R42); an edited draft has its own warehouse */
  place?: DocumentPlace;
  /** The company's day as the server computed it for this render (never the device's clock). */
  today: string; warehouses: WarehouseOption[]; fractions: Record<string, boolean>; branchNames: Record<string, string>; initial: WriteOffDraftValues; canSave: boolean;
  /** Design previews: `saveAs` answers a save «saved» (PREVIEW_SAVE_MS later) with this number instead of calling the server;
   *  `stallMs` shortens the stall time of the re-read. */
  preview?: { problems?: Record<string, LineProblem>; errors?: DocErrors; saveAs?: string; stallMs?: number };
}) {
  const t = useTranslations("inventory.stock.writeOffs");
  const tc = useTranslations("inventory.stock.common");
  const savedBefore = useSavedBefore();
  const ui = useUiMessages();
  const at = usePlace(place);
  const locale = useLocale();
  const router = useRouter();
  const notify = useNotify();
  const docErrors = useDocErrors();
  const intent = useIntentKey();
  const formCreated = useFormCreated();
  // a NEW document's warehouse follows the shell (null: Next keeps this page alive) until an edit of any field settles it, as in the money forms
  const [state, setState] = useState(() => ({ ...initial, warehouseId: initial.id ? initial.warehouseId : null as string | null }));
  const v = { ...state, warehouseId: state.warehouseId ?? initial.warehouseId };
  const setV = (update: (cur: typeof v) => typeof v) => setState((cur) => update({ ...cur, warehouseId: cur.warehouseId ?? v.warehouseId }));
  const trackDay = useDefaultDay(today, v.docDate, (docDate) => setState((cur) => ({ ...cur, docDate })));
  const [problems, setProblems] = useState<Record<string, LineProblem>>(preview?.problems ?? {});
  const [errors, setErrors] = useErrorState<DocErrors>(preview?.errors ?? NO_ERRORS);
  const [pending, setPending] = useState(false);
  // a NEW document that the server confirmed: it is saved even if the re-read that moves the page stalls, so leaving asks nothing (n1)
  const [created, setCreated] = useState(false);
  // the re-read (or the move to the new document) that follows a save: until it is in, entry waits, so nothing typed meanwhile is
  // dropped by the remount it causes (round 3 minor 2)
  const [rereading, startReread] = useTransition();
  // a re-read that never answers (a stalled line) must not hold entry forever: after the shared stall time entry is released and the
  // page says it could not refresh, with a reload; the save itself was confirmed (M4-2)
  const rereadStalled = usePendingStall(rereading, undefined, preview?.stallMs);
  const busy = pending || (rereading && !rereadStalled);
  const pickerRef = useRef<HTMLInputElement>(null);
  // the confirmation, the focus and the scroll to it outlast the remount (R3-1, round 3 minor 1, M4-1)
  const own = useOwnSave(busy, pickerRef);
  const wh = warehouses.find((w) => w.id === v.warehouseId);
  const refusal = useDateRefusal();
  const head = (x: WriteOffDraftValues) => writeOffHead(x, today);
  const savedSig = docSignature(head(initial), initial.lines);
  // a new document has nothing stored yet: nothing to compare
  useReportDraft(initial.id ? docSignature(head(v), v.lines) : savedSig, savedSig);

  const lineItem = (n: number) => v.lines[n - 1]?.itemLabel ?? "";

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (busy) return;
    own.clear();
    const lines = linePayloads(v.lines);
    // an empty or unfinished date is refused by the field itself (it shows its problem when the form is submitted)
    if (v.docDate === "") return;
    if (!lines.ok) { setProblems(lines.problems); return; }
    if (!v.warehouseId) { setErrors({ ...NO_ERRORS, fields: { warehouse_id: at.chooseWarehouse } }); return; }
    setProblems({});
    setPending(true);
    try {
      const res = await (preview?.saveAs ? previewSaved({ id: v.id ?? "", number: preview.saveAs }) : saveAdjustmentAction({
        companyId, id: v.id, requestId: v.id ? undefined : intent.get(), warehouseId: v.warehouseId, reason: v.reason, note: v.note, docDate: docDatePayload(v.docDate, today),
        lines: lines.lines.map((l) => ({ ...l, reason: (l.reason || undefined) as AdjustmentReason | undefined })),
      })).catch(() => undefined);
      if (!res) { setErrors(docErrors(undefined, true)); return; }
      if (!res.ok) {
        if (isConflict(res)) { intent.reset(); setErrors({ ...NO_ERRORS, form: savedBefore(res) }); return; }
        setErrors(docErrors(res, false, { dateEditable: true, lineItem, today })); return;
      }
      setErrors(NO_ERRORS);
      intent.reset();
      const d = res.data as { id: string; number: string };
      if (v.id) { own.saved(t("saved", { number: d.number })); startReread(() => router.refresh()); }
      else { setCreated(true); formCreated(); notify.success(t("saved", { number: d.number })); startReread(() => router.push(carryBranch(`/${companyId}/inventory/write-offs/${d.id}`, window.location.search))); }
    } finally {
      setPending(false);
    }
  }

  // C11 (nav N3): the warehouses page, or who adds one
  if (warehouses.length === 0) return <Alert tone="warning" action={<FixLink fix={{ id: "warehouses" }} />}>{tc("noWarehouse")}</Alert>;
  return (
    <Form onSubmit={submit}>
      {/* a NEW document has no DraftScope: it warns by itself once anything differs from the blank form (the stored draft's scope does it for edited drafts) */}
      <LeaveGuard when={!initial.id && !created && hasEdits(docSignature(head(v), v.lines), savedSig, busy)} messages={ui.leave} />
      <Card>
        <Stack>
          <Columns>
            <SearchSelect label={tc("warehouse")} messages={ui.select} onSame={() => setV((cur) => cur)} value={v.warehouseId} disabled={!canSave || busy} error={errors.fields.warehouse_id} placeholder={at.chooseWarehouse} hint={at.warehouseHint(v.warehouseId, warehouses)} onChange={(id) => setV((cur) => ({ ...cur, warehouseId: id }))}
              options={warehouses.map((w) => ({ value: w.id, label: `${nameOf(w, locale)} — ${branchNames[w.branchId] ?? ""}` }))} />
            <Select label={t("reason")} value={v.reason} disabled={!canSave || busy} error={errors.fields.reason} onChange={(e) => setV((cur) => ({ ...cur, reason: e.target.value as AdjustmentReason }))}
              options={ADJUSTMENT_REASONS.map((r) => ({ value: r, label: t(`reasons.${r}`) }))} />
          </Columns>
          <DocDateField label={t("docDate")} value={v.docDate} today={today} onChange={(docDate) => { trackDay(v.docDate, docDate); setV((cur) => ({ ...cur, docDate })); setErrors(withoutDateError); refusal.clear(); }} disabled={!canSave || busy} error={errors.fields.doc_date ?? refusal.text} />
          <Textarea label={tc("docNote")} value={v.note} maxLength={400} rows={2} disabled={!canSave || busy} error={errors.fields.note}
            hint={v.reason === "other" ? t("otherNote") : undefined} onChange={(e) => setV((cur) => ({ ...cur, note: e.target.value }))} />
        </Stack>
      </Card>
      <Card>
        <Stack>
          <Heading>{tc("lines")}</Heading>
          <DocLinesEditor companyId={companyId} branchId={wh?.branchId ?? null} warehouseId={v.warehouseId} fractions={fractions} lines={v.lines} withReason
            onChange={(update) => setV((cur) => ({ ...cur, lines: update(cur.lines) }))} problems={problems} serverErrors={errors.lines} disabled={!canSave || busy} label={tc("lines")} pickerRef={pickerRef} />
        </Stack>
      </Card>
      <ErrorAlert error={errors.form} refusal={errors.refusal} />
      {rereadStalled ? <WarningAlert action={<Button variant="ghost" onClick={() => window.location.reload()}>{tc("reload")}</Button>}>{tc("rereadStalled")}</WarningAlert> : null}
      {canSave ? (
        <StickyBar>
          <Row><Button variant="primary" type="submit" pending={busy} pendingLabel={t("saving")} disabled={v.lines.length === 0}>{t("save")}</Button></Row>
        </StickyBar>
      ) : null}
    </Form>
  );
}

/** WriteOffEditor that opens empty on the next visit after a successful create (FreshForm, T007 T7-F). A NEW document only («إتلاف جديد»): an edited draft (initial.id) or a refused save keeps its lines. */
export function WriteOffEditor(props: Parameters<typeof WriteOffEditorBody>[0]) {
  return <FreshForm><WriteOffEditorBody {...props} /></FreshForm>;
}
