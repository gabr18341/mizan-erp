"use client";

import { useTranslations } from "next-intl";
import { useRefusalError } from "@/lib/hooks/useRefusalError";
import { Suspense, lazy, useRef, useState } from "react";
import type { FormEvent } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { Form } from "@/components/ui/Form";
import { QuantityInput } from "@/components/ui/QuantityInput";
import { TextInput } from "@/components/ui/inputs";
import { List, ListItem } from "@/components/ui/List";
import { Row, Stack } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import { isoToDisplay } from "@/lib/date/dates";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { ActionResult } from "@/lib/actions/result";
import type { ApproverOption, Me } from "@/types/stock";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { cancelTransferAction, receiveTransferAction, sendTransferAction } from "../../actions";
import { DocDateField } from "./DocDateField";
import { isConflict, useDocErrors, useIntentKey, useSayWarnings } from "./doc-client";
import { docDatePayload, receiveMin, rowAtPosition } from "./doc-date";
import { approvalRefusal, baseQtyIssue, receivePlan, shortageContext, shortagePath } from "./stock-model";
import { useClearOnDateSaved, useDraftDirty, useReportDateRefusal } from "./draft-scope-ctx";
import { isolated, unbroken } from "./stock-format";
import type { ReactNode } from "react";
import type { ReceiveProblem } from "./stock-model";
import { fmtNum } from "./stock-format";

const stale = (r: { ok: boolean; code?: string; detail?: unknown }) =>
  !r.ok && r.code === "VALIDATION_FAILED" && ((r.detail as { errors?: { field: string; code: string }[] } | undefined)?.errors ?? []).some((e) => e.field === "version" && e.code === "stale");

// loaded on first need with React.lazy, not next/dynamic: next/dynamic adds its own loader (and the server's async-storage shims) to
// the page's first load; the dialog only ever renders after a click (fix wave 6 round 1, bundle budget)
const StockApproval = lazy(() => import("./StockApproval").then((m) => ({ default: m.StockApproval })));

export type ReceiveRow = { lineId: string; lineNo: number; item: string; batch: string | null; unit: string; sent: string; decimals: number;
  /** R54: present only on a whole-only base when the line is in another unit: the received quantity x factor must be whole */
  base?: { factor: string; unit: string; isWeighed: boolean } };

/** Draft: send / cancel. Sent: cancel (source side) and the receipt (destination side). Every button relies on the RPC's refusal. */
export function TransferActions({ companyId, today, transfer, me, canSend, canReceive, rows, approvers, names, summary, preview }: {
  companyId: string;
  /** The company's day as the server computed it for this render (never the device's clock). */
  today: string;
  transfer: { id: string; number: string; status: "draft" | "sent" | "received" | "cancelled"; from: string; to: string; lineCount: number; updatedAt?: string;
    /** The send date (yyyy-mm-dd): a receipt is never dated before it (O32). */
    sendDate?: string | null;
    /** The destination warehouse: an auto-received send names it when the refusal comes from there. */
    toId?: string };
  me: Me | null; canSend: boolean; canReceive: boolean; rows: ReceiveRow[]; approvers: ApproverOption[];
  names: { lines: string };
  /** The stored lines, shown in the send confirmation (what will leave the warehouse). */
  summary?: ReactNode;
  /** Design previews: sample entries; `sendStale` answers a send with «the draft changed» (another session saved it); `receiveDate` starts
   *  the receipt on that day; `fail` answers the send / the receipt with a prepared refusal (a closed period, a date before the send). */
  preview?: { entries?: Record<string, { text: string; note: string }>; approval?: boolean; tried?: boolean; sendStale?: boolean; receiveDate?: string;
    fail?: { send?: ActionResult<never>; receive?: ActionResult<never> } };
}) {
  const t = useTranslations("inventory.stock.transfers");
  const tc = useTranslations("inventory.stock.common");
  const ta = useTranslations("inventory.stock.approval");
  const dirty = useDraftDirty();
  const ui = useUiMessages();
  const te = useTranslations("errors");
  const baseError = (r: ReceiveRow): string | undefined => {
    const text = entries[r.lineId]?.text ?? "";
    if (!r.base) return undefined;
    // the row carries the rule only on a whole-only base in another unit: ask the shared helper with that shape
    const issue = baseQtyIssue({ isWeighed: r.base.isWeighed, baseUnitId: "base" }, "line", r.base.factor, text, { base: false });
    return issue ? te("field.fraction_base_qty", { qty: text, unit: r.unit, base_qty: issue.baseQty, base_unit: r.base.unit }) : undefined;
  };
  const notify = useNotify();
  const { refresh, settling } = useSettledRefresh();
  const sayWarnings = useSayWarnings();
  const docErrors = useDocErrors();
  const reportDateRefusal = useReportDateRefusal();
  // a send names the document's lines by number; a receipt by the 1-based position in the lines it sent (the receipt lists every row, in order)
  const lineItem = (n: number) => rows.find((r) => r.lineNo === n)?.item ?? "";
  const warehouse = (id: string) => (id === transfer.toId ? transfer.to : undefined);
  const intent = useIntentKey();
  const [dialog, setDialog] = useState<"send" | "cancel" | null>(null);
  const [reason, setReason] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError, refusal] = useRefusalError();
  /** the server's refusal behind the sentence receive() returns (its fix action, nav N3) */
  const lastRefusal = useRef<ActionResult<unknown> | null>(null);
  const [entries, setEntries] = useState<Record<string, { text: string; note: string }>>(preview?.entries ?? {});
  const [tried, setTried] = useState(preview?.tried ?? false);
  const [approval, setApproval] = useState(preview?.approval ?? false);
  const [lineErrors, setLineErrors] = useErrorState<Record<number, string>>({});
  // the receive date (O32): "" until the field fills itself with today; only a past day is sent
  const [receiveDate, setReceiveDate] = useState(preview?.receiveDate ?? "");
  const [dateError, setDateError] = useErrorState<string | null>(null);
  useClearOnDateSaved(transfer.sendDate, () => { setError(null); setLineErrors({}); });

  const plan = receivePlan(rows.map((r) => ({ lineId: r.lineId, sent: r.sent, decimals: r.decimals })), entries);
  const shortRows = rows.filter((r) => plan.short.includes(r.lineId));
  const path = me ? shortagePath(me) : "approval";

  async function act(kind: "send" | "cancel") {
    setPending(true); setError(null);
    if (kind === "send") reportDateRefusal(null);
    try {
      const res = await (kind === "send" && preview?.sendStale ? Promise.resolve({ ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors: [{ field: "version", code: "stale" }] } }) : kind === "send" && preview?.fail?.send ? Promise.resolve(preview.fail.send) : kind === "send" ? sendTransferAction({ companyId, transferId: transfer.id, expectedUpdatedAt: transfer.updatedAt }) : cancelTransferAction({ companyId, transferId: transfer.id, reason })).catch(() => undefined);
      if (!res) { setError(docErrors(undefined, true).form); return; }
      if (!res.ok) {
        // the draft was saved in another session after this page read it: re-read and let the person look again (m-e)
        if (stale(res)) { setDialog(null); setError(t("changed")); refresh(); return; }
        // a send is judged on the draft's date: its refusals name the date, which the open editor marks too
        const e = docErrors(res, false, kind === "send" ? { dateEditable: true, lineItem, today, warehouse } : undefined);
        if (kind === "send") reportDateRefusal(e.fields.doc_date ?? null);
        setError(e.form, res); return;
      }
      const d = res.data as { alreadyDone?: boolean; auto_received?: boolean };
      setDialog(null);
      notify.success(d.alreadyDone ? t("alreadyDone") : kind === "cancel" ? t("cancelled") : d.auto_received ? t("autoReceived") : t("sent"), { key: transfer.id, doc: ofThisPage(transfer.id, transfer.number) });
      sayWarnings(res.data, res.warnings, ofThisPage(transfer.id, transfer.number), kind);
      refresh();
    } finally {
      setPending(false);
    }
  }

  /** The receipt, with the shortage approver's token when there is one. Returns an error sentence, or null when done. */
  async function receive(token?: string): Promise<string | null> {
    if (!plan.ok) return null;
    setPending(true);
    try {
      const res = await (preview?.fail?.receive ? Promise.resolve(preview.fail.receive) : receiveTransferAction({
        companyId, transferId: transfer.id, requestId: intent.get(), lines: plan.lines, docDate: docDatePayload(receiveDate, today), approvalToken: token,
      })).catch(() => undefined);
      if (!res) return docErrors(undefined, true).form;
      if (!res.ok) {
        if (isConflict(res)) { intent.reset(); return tc("stepConflict"); }
        if (res.code === "APPROVAL_REQUIRED" && !token) { setApproval(true); return null; }
        const why = token ? approvalRefusal(res, "token") : null;
        if (why === "notAllowed" || why === "expired") return ta(`refusal.${why}`);
        const rowAt = (n: number) => rowAtPosition(plan.lines, rows, n);
        const e = docErrors(res, false, { dateEditable: true, lineItem: (n) => rowAt(n)?.item ?? "", today });
        setDateError(e.fields.doc_date ?? null);
        setLineErrors(Object.fromEntries(Object.entries(e.lines).flatMap(([n, m]) => { const r = rowAt(Number(n)); return r ? [[r.lineNo, m]] : []; })));
        lastRefusal.current = res;
        return e.form;
      }
      intent.reset();
      setApproval(false);
      const d = res.data as { shortage?: boolean };
      notify.success(d.shortage ? t("receivedShort", { lines: tc("lineCount", { count: shortRows.length }) }) : t("received"), { key: transfer.id, doc: ofThisPage(transfer.id, transfer.number) });
      sayWarnings(res.data, res.warnings, ofThisPage(transfer.id, transfer.number), "receive");
      refresh();
      return null;
    } finally {
      setPending(false);
    }
  }

  async function submitReceipt(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    setTried(true); setError(null); setDateError(null);
    // an empty or unfinished date is refused by the field itself (it shows its problem when the form is submitted)
    if (!plan.ok || pending || settling || receiveDate === "") return;
    if (plan.short.length > 0 && path === "approval") { setApproval(true); return; }
    lastRefusal.current = null;
    const said = await receive();
    setError(said, lastRefusal.current);
  }

  const problemText = (lineId: string): string | undefined => {
    const p = (plan.ok ? undefined : plan.problems[lineId]) as ReceiveProblem | undefined;
    if (!p || !tried) return undefined;
    if (p === "missing" || p === "exceeds" || p === "noteRequired") return tc(`problems.${p}`);
    return undefined; // a malformed number is shown under its own field (QuantityInput)
  };

  return (
    <Stack>
      {transfer.status === "draft" && canSend && dirty ? <Alert tone="warning">{tc("saveFirst")}</Alert> : null}
      {transfer.status === "draft" && canSend ? (
        <Row>
          <Button variant="primary" pending={settling} disabled={dirty} onClick={() => { setError(null); setDialog("send"); }}>{t("send")}</Button>
          <Button variant="danger" disabled={settling} onClick={() => { setError(null); setDialog("cancel"); }}>{t("cancel")}</Button>
        </Row>
      ) : null}
      {transfer.status === "sent" && canSend ? <Row><Button variant="danger" disabled={settling} onClick={() => setDialog("cancel")}>{t("cancel")}</Button></Row> : null}
      {transfer.status === "sent" && !canReceive ? <Text variant="meta">{t("waitingReceive", { to: transfer.to })}</Text> : null}

      {transfer.status === "sent" && canReceive ? (
        <Card>
          <Form onSubmit={submitReceipt}>
            <Heading>{t("receiveTitle")}</Heading>
            <Text>{t("receiveIntro", { from: transfer.from })}</Text>
            <Row>
              <Button onClick={() => setEntries(Object.fromEntries(rows.map((r) => [r.lineId, { text: r.sent, note: entries[r.lineId]?.note ?? "" }])))}>{t("allAsSent")}</Button>
            </Row>
            <DataTable editable gridFrom="md" label={t("receiveTitle")} rows={rows} rowKey={(r) => r.lineId}
              rowError={(r) => problemText(r.lineId) ?? lineErrors[r.lineNo]} errorSummary={ui.tableErrors}
              columns={[
                { key: "item", header: tc("item"), kind: "name", cell: (r) => <>{r.item}{r.batch ? <> · <bdi>{unbroken(r.batch)}</bdi></> : null}</> },
                { key: "sent", header: t("sentQty"), kind: "num", cell: (r) => `${fmtNum(r.sent)} ${r.unit}` },
                {
                  key: "received", header: t("receivedQty"), size: "l", cell: (r) => (
                    <QuantityInput labelHidden label={`${t("receivedQty")} — ${r.item}${r.batch ? ` ${r.batch}` : ""}`} value={entries[r.lineId]?.text ?? ""} unit={r.unit} decimals={r.decimals} messages={ui.quantity} error={baseError(r)}
                      onChange={(text) => setEntries({ ...entries, [r.lineId]: { text, note: entries[r.lineId]?.note ?? "" } })} />
                  ),
                },
                {
                  key: "note", header: tc("note"), size: "l", cell: (r) => (
                    <TextInput labelHidden label={`${tc("note")} — ${r.item}${r.batch ? ` ${r.batch}` : ""}`} value={entries[r.lineId]?.note ?? ""} maxLength={400}
                      onChange={(e) => setEntries({ ...entries, [r.lineId]: { text: entries[r.lineId]?.text ?? "", note: e.target.value } })} />
                  ),
                },
              ]} />
            {plan.short.length > 0 ? (
              <Alert tone="warning">
                {t("shortIntro", { lines: tc("lineCount", { count: plan.short.length }), from: transfer.from })} {path === "self" ? t("shortSelf") : null}
              </Alert>
            ) : null}
            <DocDateField label={t("receiveDate")} today={today} value={receiveDate} onChange={(d) => { setReceiveDate(d); setDateError(null); }} min={receiveMin(transfer.sendDate)} error={dateError ?? undefined}
              hint={transfer.sendDate ? t("receiveDateHint", { sent: isoToDisplay(transfer.sendDate) }) : undefined} />
            <Text variant="meta">{tc("retrySafe")}</Text>
            {/* the date's own refusal is under the date field; the banner would only say it twice */}
            <ErrorAlert error={error && error !== dateError ? error : null} refusal={refusal} />
            <Row><Button variant="primary" type="submit" pending={pending || settling} pendingLabel={t("receiving")}>{t("receive")}</Button></Row>
          </Form>
        </Card>
      ) : null}

      {!(transfer.status === "sent" && canReceive) ? <ErrorAlert error={dialog ? null : error} refusal={refusal} /> : null}

      <ConfirmDialog open={dialog === "send"} title={t("sendTitle")} onClose={() => setDialog(null)} onConfirm={() => void act("send")} confirmLabel={t("send")}
        cancelLabel={tc("back")} pending={pending} stall={{ message: ui.stalled }} notices={<ErrorAlert error={error} refusal={refusal} />}>
        <Text>{t("sendConfirm", { lines: names.lines, from: transfer.from, to: transfer.to })}</Text>
        {summary}
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "cancel"} title={t("cancelTitle")} onClose={() => { setDialog(null); setReason(""); }} onConfirm={() => void act("cancel")}
        confirmLabel={t("cancel")} cancelLabel={tc("back")} tone="danger" pending={pending} stall={{ message: ui.stalled }} notices={<ErrorAlert error={error} refusal={refusal} />}
        reason={{ label: t("cancelReason"), value: reason, onChange: setReason }}>
        <Text>{transfer.status === "sent" ? t("cancelSent", { from: transfer.from }) : t("cancelDraft")}</Text>
      </ConfirmDialog>
      {approval ? (
        <Suspense fallback={null}>
        <StockApproval open title={t("approveShortage", { number: isolated(transfer.number) })} companyId={companyId} approvers={approvers}
          context={shortageContext(transfer.id)} onToken={(token) => receive(token)} onClose={() => setApproval(false)}>
          <Text>{t("shortIntro", { lines: tc("lineCount", { count: shortRows.length }), from: transfer.from })}</Text>
          <List>
            {shortRows.map((r) => (
              <ListItem key={r.lineId}>{t("shortLine", { item: r.batch ? `${r.item} ${r.batch}` : r.item, sent: fmtNum(r.sent), unit: r.unit, received: fmtNum((plan.ok ? plan.lines.find((l) => l.lineId === r.lineId)?.qtyReceived : undefined) ?? entries[r.lineId]?.text ?? "0") })}{entries[r.lineId]?.note ? ` — ${entries[r.lineId]?.note}` : ""}</ListItem>
            ))}
          </List>
        </StockApproval>
        </Suspense>
      ) : null}
    </Stack>
  );
}
