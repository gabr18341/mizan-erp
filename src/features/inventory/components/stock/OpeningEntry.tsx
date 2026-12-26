"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useLocale, useTranslations } from "next-intl";
import { useRefusalError } from "@/lib/hooks/useRefusalError";
import { useRouter } from "next/navigation";
import { useEffect, useState } from "react";
import { Alert, ErrorAlert, PageState } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import type { Column } from "@/components/ui/DataTable";
import { FileInput } from "@/components/ui/FileInput";
import { DateInput } from "@/components/ui/DateInput";
import { stopAtUnreadDate } from "@/components/ui/unread-date";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { quantityMessage, QuantityInput } from "@/components/ui/QuantityInput";
import { CodeInput, TextInput } from "@/components/ui/inputs";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Row, Stack, StickyBar } from "@/components/ui/layout";
import { Heading, SrOnly, Text } from "@/components/ui/text";
import type { DocumentPlace } from "@/lib/branch/document-default";
import { usePlace } from "@/lib/hooks/usePlace";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { fieldMessage } from "@/lib/actions/error-message";
import type { QuantityProblem } from "@/lib/money/numerals";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { useNotify } from "@/lib/hooks/useNotify";
import { applyOpeningAction, validateOpeningAction } from "../../actions";
import { useDocErrors, useSayWarnings, valuesOf } from "./doc-client";
import { OPENING_COST_DECIMALS, OPENING_QTY_DECIMALS, OPENING_ROWS_CAP, openingClientErrors, openingRowsPayload } from "./stock-model";
import type { OpeningDraft } from "./stock-model";
import { fmtIsoDate, fmtNum, unbroken } from "./stock-format";

/** Cost words come from the server-only message namespace (inventoryCost), handed over as props for a member who may see cost. */
export type OpeningCostLabels = { unitCost: string; /** with {value} */ value: string };

let seq = 0;
const blank = (warehouseCode: string): OpeningDraft => ({ key: `r${seq++}`, warehouseCode, itemCode: "", unit: "", qty: "", unitCost: "", batchNo: "", expiryDate: "" });

type Check = { signature: string; valid: boolean; rows: number; items: number; entryDate: string | null; truncated: boolean; errors: Record<number, Record<string, string>>; count: number };

/**
 * Opening stock entry: rows of warehouse code, item code, unit, quantity, unit cost (and batch/expiry for a tracked item). "Check" runs
 * opening_stock_validate and marks each row's problems; "Apply" is offered only for exactly the content that was checked and runs
 * opening_stock_apply with one request id until it is recorded (a double tap, a retry, a file corrected after a lost answer: the stock is entered once). 1000 rows at most (R28/R29).
 */
export function OpeningEntry({ companyId, warehouseCodes, defaultWarehouseCode: first, place, cost, preview }: {
  companyId: string; warehouseCodes: { code: string; label: string; branchId: string }[];
  /** R42: the warehouse the first row starts in (the document branch's); "" = it has none, the person chooses */
  defaultWarehouseCode: string; place: DocumentPlace; cost: OpeningCostLabels;
  preview?: { rows?: OpeningDraft[]; check?: Check; applied?: { id: string; rows: number; value: string; replayed?: boolean } };
}) {
  const t = useTranslations("inventory.stock.opening");
  const tc = useTranslations("inventory.stock.common");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const at = usePlace(place);
  const router = useRouter();
  const docErrors = useDocErrors();
  const [rows, setRows] = useState<OpeningDraft[]>(preview?.rows ?? [blank(first)]);
  // Next keeps this page alive: when the shell's branch changed meanwhile, a grid nothing was typed in starts over in the new one
  const [startedIn, setStartedIn] = useState(first);
  if (startedIn !== first) {
    setStartedIn(first);
    const r = rows[0];
    if (rows.length === 1 && r.warehouseCode === startedIn && !r.itemCode && !r.unit && !r.qty && !r.unitCost && !r.batchNo && !r.expiryDate) setRows([blank(first)]);
  }
  const locale = useLocale();
  // rows read from a file (R45) are shown, not edited: the person fixes the file and reads it again
  const [fromFile, setFromFile] = useState<{ name: string; lines: number[] } | null>(null);
  const [fileName, setFileName] = useState<string | null>(null);
  const [fileProblems, setFileProblems] = useState<string[]>([]);
  const [reading, setReading] = useState(false);
  const [check, setCheck] = useState<Check | null>(preview?.check ?? null);
  const [client, setClient] = useState<Record<string, string>>({});
  const [pending, setPending] = useState(false);
  const [error, setError, refusal] = useRefusalError();
  const [confirm, setConfirm] = useState(false);
  const notify = useNotify();
  const sayWarnings = useSayWarnings();
  /** an opening has no number of its own: the way to it is its page */
  const openingDoc = (id: string) => ({ id, label: t("openDocument"), href: hrefWithBranch(`/${companyId}/inventory/opening/${id}`, null) });
  const applied = (id: string, count: number, value: string) => notify.success(`${t("applied", { rows: count })} ${cost.value.replace("{value}", fmtNum(value))}`,
    { key: "opening", doc: openingDoc(id) });
  // design previews: what an answer said
  useEffect(() => {
    if (!preview?.applied) return;
    applied(preview.applied.id, preview.applied.rows, preview.applied.value);
    if (preview.applied.replayed) sayWarnings({ replayed: true, warnings: null }, [], openingDoc(preview.applied.id), "apply");
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);
  const requestId = useDocumentRequestId();
  const payload = openingRowsPayload(rows);
  const signature = JSON.stringify(payload);
  const checked = check?.signature === signature && check.valid;

  const set = (key: string, patch: Partial<OpeningDraft>) => setRows(rows.map((r) => (r.key === key ? { ...r, ...patch } : r)));

  async function validate() {
    setError(null);
    const errs = openingClientErrors(rows);
    setClient(errs);
    if (Object.keys(errs).length) { setCheck(null); return; }
    setPending(true);
    try {
      const res = await validateOpeningAction({ companyId, rows: payload }).catch(() => undefined);
      if (!res || !res.ok) { setError(docErrors(res, !res).form, res); setCheck(null); return; }
      const d = res.data as { valid: boolean; errors: ({ row: number; field: string; code: string } & Record<string, unknown>)[]; rows: number; items: number; entry_date: string | null; truncated: boolean };
      const byRow: Record<number, Record<string, string>> = {};
      for (const e of d.errors ?? []) {
        if (e.row === undefined) continue;
        (byRow[e.row] ??= {})[e.field] = fieldMessage(te, e.field, e.code, valuesOf(e));   // R54: fraction_base_qty names both units
      }
      const formLevel = (d.errors ?? []).find((e) => e.row === undefined);
      if (formLevel) setError(te.has(`form.${formLevel.field}.${formLevel.code}`) ? te(`form.${formLevel.field}.${formLevel.code}`) : fieldMessage(te, formLevel.field, formLevel.code));
      setCheck({ signature, valid: d.valid, rows: d.rows, items: d.items, entryDate: d.entry_date, truncated: d.truncated, errors: byRow, count: Object.keys(byRow).length });
    } finally {
      setPending(false);
    }
  }

  async function apply() {
    setPending(true); setError(null);
    try {
      const res = await applyOpeningAction({ companyId, requestId: requestId.get(), rows: payload }).catch(() => undefined);
      if (!res) { setError(docErrors(undefined, true).form); return; }
      if (!res.ok) {
        // entered already, with other rows: said, the page read again shows it, and only another press enters these too
        if (requestId.refused(res)) { setConfirm(false); router.refresh(); return; }
        const e = docErrors(res);
        const byRow: Record<number, Record<string, string>> = e.rows;
        if (Object.keys(byRow).length) setCheck({ signature, valid: false, rows: rows.length, items: 0, entryDate: null, truncated: false, errors: byRow, count: Object.keys(byRow).length });
        setError(e.form, res); return;
      }
      requestId.reset();
      const d = res.data as { id: string; rows: number; value: number | string };
      setConfirm(false);
      applied(d.id, d.rows, String(d.value ?? "0"));
      sayWarnings(res.data, res.warnings, openingDoc(d.id), "apply");
      // back to an empty grid: a file applied is done with (m-i)
      setRows([blank(first)]); setCheck(null); setFromFile(null); setFileName(null); setFileProblems([]);
      router.refresh();
    } finally {
      setPending(false);
    }
  }

  /** A new row, and its first field takes focus (in cards the new card appears above the button). */
  function addRow() {
    const n = rows.length + 1;
    setRows((cur) => [...cur, blank(cur[cur.length - 1]?.warehouseCode ?? first)]);
    setTimeout(() => focusLabelled(`${t("warehouseCode")} — ${t("rowN", { n })}`), 0);
  }

  const cell = (r: OpeningDraft, i: number, field: string) => {
    const c = client[`${i + 1}.${field}`];
    if (c) return c === "required" ? te("field.required") : c === "invalid" ? tc("problems.qty") : quantityMessage(c as Exclude<QuantityProblem, null>, ui.quantity, field === "unit_cost" ? OPENING_COST_DECIMALS : OPENING_QTY_DECIMALS);
    return check?.signature === signature ? check.errors[i + 1]?.[field] : undefined;
  };
  const rowError = (r: OpeningDraft, i: number) => {
    const all = ["warehouse", "item", "unit", "qty", "unit_cost", "batch_no", "expiry_date", "fiscal_year"].map((f) => cell(r, i, f)).filter(Boolean);
    if (!all.length) return undefined;
    // from a file, a problem names the line the person sees in the file
    return fromFile ? `${t("fileLine", { line: fromFile.lines[i] ?? i + 1 })}: ${all.join(" · ")}` : all.join(" · ");
  };
  const fileColumns: Column<OpeningDraft>[] = [
    { key: "n", header: t("line"), kind: "name", cell: (_r, i) => t("fileLine", { line: fromFile?.lines[i] ?? i + 1 }) },
    { key: "wh", header: t("warehouseCode"), cell: (r) => <bdi>{r.warehouseCode}</bdi> },
    { key: "item", header: t("itemCode"), cell: (r) => <bdi>{unbroken(r.itemCode)}</bdi> },
    { key: "unit", header: t("unit"), cell: (r) => r.unit },
    { key: "qty", header: t("qty"), kind: "num", cell: (r) => <bdi dir="ltr">{r.qty}</bdi> },
    { key: "cost", header: cost.unitCost, kind: "num", cell: (r) => <bdi dir="ltr">{r.unitCost}</bdi> },
    { key: "batch", header: t("batchNo"), cell: (r) => (r.batchNo ? <bdi>{unbroken(r.batchNo)}</bdi> : "—") },
    { key: "expiry", header: t("expiry"), cell: (r) => (r.expiryDate ? fmtIsoDate(r.expiryDate) || r.expiryDate : "—") },
  ];

  async function readFile(file: File) {
    setFileProblems([]); setCheck(null); setError(null);
    let m: typeof import("./opening-file");
    try {
      m = await import("./opening-file");   // the reader is loaded now, not with the page (bundle budget)
    } catch {
      setFileProblems([t("file.read_failed")]);
      return;
    }
    const bad = m.checkImportFile(file);
    if (bad) { setFileProblems([bad.code === "too_large" ? t("file.too_large", { max: bad.max }) : t(`file.${bad.code}`)]); return; }
    setFileName(file.name);
    setReading(true);
    try {
      const parsed = await m.readOpeningFile(file);
      if (parsed.problems.length) {
        setFileProblems(parsed.problems.map((p) => p.code === "too_many_rows" ? t("file.too_many_rows", { max: p.max })
          : p.code === "empty_file" ? t("file.empty_file") : t(`file.${p.code}`, { column: p.code === "unknown_column" ? p.column : m.openingHeader(p.column, locale) })));
        return;
      }
      setFromFile({ name: file.name, lines: parsed.lines });
      setRows(parsed.rows);
    } catch {
      setFileProblems([t("file.read_failed")]);
    } finally {
      setReading(false);
    }
  }

  async function downloadTemplate() {
    const { buildOpeningTemplateCsv } = await import("./opening-file");
    const blob = new Blob([buildOpeningTemplateCsv(locale === "en" ? "en" : "ar")], { type: "text/csv;charset=utf-8" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    // an ASCII name: Chrome ignored an Arabic download name and saved the file as "download", without .csv
    a.download = "opening-stock-template.csv";
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  }

  return (
    <Stack gap="lg">
      <Card>
        <Stack>
          <Heading>{t("fromFile")}</Heading>
          <Text variant="meta">{t("fileHint")}</Text>
          <Row>
            <Button onClick={() => void downloadTemplate()}>{t("template")}</Button>
          </Row>
          <FileInput messages={ui.file} label={t("fileLabel")} buttonLabel={t("chooseFile")} statusText={reading ? t("reading") : fileName ?? t("noFile")} loadingHint={t("fileLoading")}
            accept=".csv,.xlsx" disabled={reading || pending} onFile={(f) => void readFile(f)} />
          {fileProblems.map((p) => <PageState key={p} tone="error">{p}</PageState>)}
          {fromFile ? <Alert tone="info">{t("readRows", { count: rows.length })}</Alert> : null}
        </Stack>
      </Card>
      <Card>
        <Stack>
          <Heading>{t("entryTitle")}</Heading>
          <Alert tone="info">{t("dateNote")}</Alert>
          <Text variant="meta">{t("capHint")}</Text>
          {!first && at.warehouseHint("", warehouseCodes) ? <Alert tone="warning">{at.warehouseHint("", warehouseCodes)}</Alert> : null}
          <DataTable editable={!fromFile} gridFrom="xl" label={t("entryTitle")} rows={rows} rowKey={(r) => r.key} rowError={rowError} errorSummary={ui.tableErrors}
            rowState={(r) => (rowError(r, rows.indexOf(r)) ? "bad" : undefined)}
            columns={fromFile ? fileColumns : [
              { key: "n", header: t("line"), kind: "name", mobileOnly: true, cell: (_r, i) => t("rowN", { n: i + 1 }) },
              {
                key: "wh", header: t("warehouseCode"), size: "m", cell: (r, i) => (
                  <SearchSelect compact labelHidden label={`${t("warehouseCode")} — ${t("rowN", { n: i + 1 })}`} messages={ui.select} value={r.warehouseCode} placeholder={first ? undefined : at.chooseWarehouse} onChange={(v) => set(r.key, { warehouseCode: v })}
                    options={warehouseCodes.map((w) => ({ value: w.code, label: at.label(w.code, w.branchId), keywords: w.label }))} />
                ),
              },
              { key: "item", header: t("itemCode"), size: "s", cell: (r, i) => <CodeInput labelHidden label={`${t("itemCode")} — ${t("rowN", { n: i + 1 })}`} value={r.itemCode} onChange={(e) => set(r.key, { itemCode: e.target.value })} /> },
              { key: "unit", header: t("unit"), size: "s", cell: (r, i) => <TextInput labelHidden label={`${t("unit")} — ${t("rowN", { n: i + 1 })}`} value={r.unit} onChange={(e) => set(r.key, { unit: e.target.value })} /> },
              { key: "qty", header: t("qty"), size: "s", cell: (r, i) => <QuantityInput labelHidden label={`${t("qty")} — ${t("rowN", { n: i + 1 })}`} value={r.qty} onChange={(v) => set(r.key, { qty: v })} messages={ui.quantity} decimals={OPENING_QTY_DECIMALS} /> },
              { key: "cost", header: cost.unitCost, size: "s", cell: (r, i) => <QuantityInput labelHidden label={`${cost.unitCost} — ${t("rowN", { n: i + 1 })}`} value={r.unitCost} onChange={(v) => set(r.key, { unitCost: v })} messages={ui.quantity} decimals={OPENING_COST_DECIMALS} /> },
              {
                // batch and expiry share one column, one under the other: the line keeps its width on a laptop screen (I-8)
                key: "batch", header: t("batchAndExpiry"), size: "date", cell: (r, i) => (
                  <Stack>
                    <CodeInput labelHidden label={`${t("batchNo")} — ${t("rowN", { n: i + 1 })}`} placeholder={t("batchNo")} value={r.batchNo} onChange={(e) => set(r.key, { batchNo: e.target.value })} />
                    <DateInput labelHidden label={`${t("expiry")} — ${t("rowN", { n: i + 1 })}`} value={r.expiryDate} onChange={(v) => set(r.key, { expiryDate: v })} messages={ui.date} />
                  </Stack>
                ),
              },
              {
                key: "remove", header: tc("remove"), kind: "actions", cell: (r, i) => (
                  <Button variant="ghost" disabled={rows.length === 1} onClick={() => setRows((cur) => cur.filter((x) => x.key !== r.key))}>×<SrOnly>{t("removeRow", { n: i + 1 })}</SrOnly></Button>
                ),
              },
            ]} />
          {fromFile ? (
            <Row><Button onClick={() => { setFromFile(null); setRows([blank(first)]); setCheck(null); }}>{t("backToGrid")}</Button></Row>
          ) : (
            <Row><Button onClick={addRow} disabled={rows.length >= OPENING_ROWS_CAP}>{t("addRow")}</Button></Row>
          )}
          {check?.signature === signature && check.valid ? (
            <PageState tone="success">{t("valid", { rows: check.rows, items: check.items })} {check.entryDate ? `(${fmtIsoDate(check.entryDate)})` : ""}</PageState>
          ) : null}
          {check?.signature === signature && !check.valid && check.count > 0 ? <PageState tone="error">{t("invalid", { count: check.count })}</PageState> : null}
          {check?.truncated ? <Text variant="meta">{t("truncated")}</Text> : null}
          {!checked ? <Text variant="meta">{t("validateFirst")}</Text> : null}
          <RecordedBefore answer={requestId.earlier} open={(id) => `/${companyId}/inventory/opening/${id}`} />
          <ErrorAlert error={confirm ? null : error} refusal={refusal} />
        </Stack>
      </Card>
      <StickyBar>
        <Row>
          <Button onClick={() => { if (!stopAtUnreadDate()) void validate(); }} pending={pending && !confirm} pendingLabel={t("validating")}>{t("validate")}</Button>
          <Button variant="primary" disabled={!checked || pending} onClick={() => { setError(null); setConfirm(true); }}>{t("apply")}</Button>
        </Row>
      </StickyBar>
      <ConfirmDialog open={confirm} title={t("applyTitle")} onClose={() => setConfirm(false)} onConfirm={() => void apply()} confirmLabel={t("apply")} cancelLabel={tc("back")}
        pending={pending} stall={{ message: ui.stalled }} notices={<ErrorAlert error={error} refusal={refusal} />}>
        <Text>{t("applyConfirm", { rows: rows.length })}</Text>
        <Text>{t("dateNote")}</Text>
        <Text variant="meta">{tc("retrySafe")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}

/** Focuses the control a visible label names (the labels of a grid's cells are hidden, but they name their control). */
function focusLabelled(text: string) {
  const label = [...document.querySelectorAll("label")].find((l) => l.textContent === text);
  (label?.control as HTMLElement | null | undefined)?.focus();
}
