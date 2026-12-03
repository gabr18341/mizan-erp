"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useState } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { DateInput } from "@/components/ui/DateInput";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { quantityMessage, QuantityInput } from "@/components/ui/QuantityInput";
import { CodeInput, Select, TextInput } from "@/components/ui/inputs";
import { Link } from "@/components/ui/Link";
import { Row, Stack, StickyBar } from "@/components/ui/layout";
import { Heading, SrOnly, Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { fieldMessage } from "@/lib/actions/error-message";
import type { QuantityProblem } from "@/lib/money/numerals";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { Warning } from "@/lib/actions/result";
import { applyOpeningAction, validateOpeningAction } from "../../actions";
import { DocWarnings, isConflict, useDocErrors } from "./doc-client";
import { openingClientErrors, openingRowsPayload } from "./stock-model";
import type { OpeningDraft } from "./stock-model";
import { fmtIsoDate, fmtNum } from "./stock-format";

/** Cost words come from the server-only message namespace (inventoryCost), handed over as props for a member who may see cost. */
export type OpeningCostLabels = { unitCost: string; /** with {value} */ value: string };

/** opening_stock_* take 1..1000 rows (R28/R29); the action's schema says the same (schemas.ts OPENING_MAX_ROWS). Not imported: zod stays out of the browser. */
const OPENING_MAX_ROWS = 1000;
let seq = 0;
const blank = (warehouseCode: string): OpeningDraft => ({ key: `r${seq++}`, warehouseCode, itemCode: "", unit: "", qty: "", unitCost: "", batchNo: "", expiryDate: "" });

type Check = { signature: string; valid: boolean; rows: number; items: number; entryDate: string | null; truncated: boolean; errors: Record<number, Record<string, string>>; count: number };

/**
 * Opening stock entry: rows of warehouse code, item code, unit, quantity, unit cost (and batch/expiry for a tracked item). "Check" runs
 * opening_stock_validate and marks each row's problems; "Apply" is offered only for exactly the content that was checked and runs
 * opening_stock_apply with one request id per content (a double tap or a retry is recorded once). 1000 rows at most (R28/R29).
 */
export function OpeningEntry({ companyId, warehouseCodes, cost, preview }: {
  companyId: string; warehouseCodes: { code: string; label: string; branchId: string }[]; cost: OpeningCostLabels;
  preview?: { rows?: OpeningDraft[]; check?: Check; applied?: { id: string; rows: number; value: string; replayed?: boolean } };
}) {
  const t = useTranslations("inventory.stock.opening");
  const tc = useTranslations("inventory.stock.common");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const router = useRouter();
  const docErrors = useDocErrors();
  const first = warehouseCodes[0]?.code ?? "";
  const [rows, setRows] = useState<OpeningDraft[]>(preview?.rows ?? [blank(first)]);
  const [check, setCheck] = useState<Check | null>(preview?.check ?? null);
  const [client, setClient] = useState<Record<string, string>>({});
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [confirm, setConfirm] = useState(false);
  const [done, setDone] = useState<{ id: string; rows: number; value: string; data?: unknown; warnings?: Warning[] } | null>(
    preview?.applied ? { ...preview.applied, data: preview.applied.replayed ? { replayed: true, warnings: null } : {} } : null,
  );
  const ids = useState(() => new Map<string, string>())[0];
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
      if (!res || !res.ok) { setError(docErrors(res, !res).form); setCheck(null); return; }
      const d = res.data as { valid: boolean; errors: { row: number; field: string; code: string }[]; rows: number; items: number; entry_date: string | null; truncated: boolean };
      const byRow: Record<number, Record<string, string>> = {};
      for (const e of d.errors ?? []) {
        if (e.row === undefined) continue;
        (byRow[e.row] ??= {})[e.field] = fieldMessage(te, e.field, e.code);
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
      let requestId = ids.get(signature);
      if (!requestId) { requestId = crypto.randomUUID(); ids.set(signature, requestId); }
      const res = await applyOpeningAction({ companyId, requestId, rows: payload }).catch(() => undefined);
      if (!res) { setError(docErrors(undefined, true).form); return; }
      if (!res.ok) {
        if (isConflict(res)) ids.delete(signature);
        const e = docErrors(res);
        const byRow: Record<number, Record<string, string>> = e.rows;
        if (Object.keys(byRow).length) setCheck({ signature, valid: false, rows: rows.length, items: 0, entryDate: null, truncated: false, errors: byRow, count: Object.keys(byRow).length });
        setError(e.form); return;
      }
      const d = res.data as { id: string; rows: number; value: number | string };
      setConfirm(false);
      setDone({ id: d.id, rows: d.rows, value: String(d.value ?? "0"), data: res.data, warnings: res.warnings });
      setRows([blank(first)]); setCheck(null);
      router.refresh();
    } finally {
      setPending(false);
    }
  }

  const cell = (r: OpeningDraft, i: number, field: string) => {
    const c = client[`${i + 1}.${field}`];
    if (c) return c === "required" ? te("field.required") : c === "invalid" ? tc("problems.qty") : quantityMessage(c as Exclude<QuantityProblem, null>, ui.quantity);
    return check?.signature === signature ? check.errors[i + 1]?.[field] : undefined;
  };
  const rowError = (r: OpeningDraft, i: number) => {
    const all = ["warehouse", "item", "unit", "qty", "unit_cost", "batch_no", "expiry_date", "fiscal_year"].map((f) => cell(r, i, f)).filter(Boolean);
    return all.length ? all.join(" · ") : undefined;
  };

  return (
    <Stack gap="lg">
      {done ? (
        <Alert tone="success">
          {t("applied", { rows: done.rows })} {cost.value.replace("{value}", fmtNum(done.value))}{" "}
          <Link href={hrefWithBranch(`/${companyId}/inventory/opening/${done.id}`, null)}>{tc("open")}</Link>
        </Alert>
      ) : null}
      {done ? <DocWarnings data={done.data} warnings={done.warnings} /> : null}
      <Card>
        <Stack>
          <Heading>{t("entryTitle")}</Heading>
          <Alert tone="info">{t("dateNote")}</Alert>
          <Text variant="meta">{t("capHint")}</Text>
          <DataTable editable label={t("entryTitle")} rows={rows} rowKey={(r) => r.key} rowError={rowError} errorSummary={ui.tableErrors}
            rowState={(r) => (rowError(r, rows.indexOf(r)) ? "bad" : undefined)}
            columns={[
              { key: "n", header: "#", kind: "num", cell: (_r, i) => String(i + 1) },
              {
                key: "wh", header: t("warehouseCode"), cell: (r, i) => (
                  <Select labelHidden label={`${t("warehouseCode")} — ${t("rowN", { n: i + 1 })}`} value={r.warehouseCode} onChange={(e) => set(r.key, { warehouseCode: e.target.value })}
                    options={warehouseCodes.map((w) => ({ value: w.code, label: w.label }))} />
                ),
              },
              { key: "item", header: t("itemCode"), cell: (r, i) => <CodeInput labelHidden label={`${t("itemCode")} — ${t("rowN", { n: i + 1 })}`} value={r.itemCode} onChange={(e) => set(r.key, { itemCode: e.target.value })} /> },
              { key: "unit", header: t("unit"), cell: (r, i) => <TextInput labelHidden label={`${t("unit")} — ${t("rowN", { n: i + 1 })}`} value={r.unit} onChange={(e) => set(r.key, { unit: e.target.value })} /> },
              { key: "qty", header: t("qty"), cell: (r, i) => <QuantityInput labelHidden label={`${t("qty")} — ${t("rowN", { n: i + 1 })}`} value={r.qty} onChange={(v) => set(r.key, { qty: v })} messages={ui.quantity} decimals={6} /> },
              { key: "cost", header: cost.unitCost, cell: (r, i) => <QuantityInput labelHidden label={`${cost.unitCost} — ${t("rowN", { n: i + 1 })}`} value={r.unitCost} onChange={(v) => set(r.key, { unitCost: v })} messages={ui.quantity} decimals={6} /> },
              { key: "batch", header: t("batchNo"), cell: (r, i) => <CodeInput labelHidden label={`${t("batchNo")} — ${t("rowN", { n: i + 1 })}`} value={r.batchNo} onChange={(e) => set(r.key, { batchNo: e.target.value })} /> },
              { key: "expiry", header: t("expiry"), cell: (r, i) => <DateInput labelHidden label={`${t("expiry")} — ${t("rowN", { n: i + 1 })}`} value={r.expiryDate} onChange={(v) => set(r.key, { expiryDate: v })} messages={ui.date} /> },
              {
                key: "remove", header: tc("remove"), kind: "actions", cell: (r, i) => (
                  <Button variant="ghost" disabled={rows.length === 1} onClick={() => setRows(rows.filter((x) => x.key !== r.key))}>×<SrOnly>{t("removeRow", { n: i + 1 })}</SrOnly></Button>
                ),
              },
            ]} />
          <Row><Button onClick={() => setRows([...rows, blank(rows[rows.length - 1]?.warehouseCode ?? first)])} disabled={rows.length >= OPENING_MAX_ROWS}>{t("addRow")}</Button></Row>
          {check?.signature === signature && check.valid ? (
            <Alert tone="success">{t("valid", { rows: check.rows, items: check.items })} {check.entryDate ? `(${fmtIsoDate(check.entryDate)})` : ""}</Alert>
          ) : null}
          {check?.signature === signature && !check.valid && check.count > 0 ? <Alert tone="error">{t("invalid", { count: check.count })}</Alert> : null}
          {check?.truncated ? <Text variant="meta">{t("truncated")}</Text> : null}
          {!checked ? <Text variant="meta">{t("validateFirst")}</Text> : null}
          <ErrorAlert error={confirm ? null : error} />
        </Stack>
      </Card>
      <StickyBar>
        <Row>
          <Button onClick={() => void validate()} pending={pending && !confirm} pendingLabel={t("validating")}>{t("validate")}</Button>
          <Button variant="primary" disabled={!checked || pending} onClick={() => { setError(null); setConfirm(true); }}>{t("apply")}</Button>
        </Row>
      </StickyBar>
      <ConfirmDialog open={confirm} title={t("applyTitle")} onClose={() => setConfirm(false)} onConfirm={() => void apply()} confirmLabel={t("apply")} cancelLabel={tc("back")}
        pending={pending} stall={{ message: ui.stalled }} notices={<ErrorAlert error={error} />}>
        <Text>{t("applyConfirm", { rows: rows.length })}</Text>
        <Text>{t("dateNote")}</Text>
        <Text variant="meta">{tc("retrySafe")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
