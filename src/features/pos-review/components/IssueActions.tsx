"use client";

import { useTranslations } from "next-intl";
import { useRefusalError } from "@/lib/hooks/useRefusalError";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { Link } from "@/components/ui/Link";
import { Select, TextInput } from "@/components/ui/inputs";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Actions, Panel, Row, Stack } from "@/components/ui/layout";
import { Tag } from "@/components/ui/Tag";
import { Heading, Text } from "@/components/ui/text";
import { fetchItemStock, useItemSearch } from "@/features/inventory/components/stock/doc-client";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { isoToDisplay } from "@/lib/date/dates";
import type { ActionResult } from "@/lib/actions/result";
import type { IssueActions as Allowed } from "@/lib/pos/sync-issues";
import type { IssueDocType, IssueKind } from "@/types/pos-review";
import type { LookupItem } from "@/types/inventory";
import type { BatchOption } from "@/types/stock";
import { resolveIssueAction } from "../actions";
import { codeText, isNotOpen, resolveMessage, retryWarningCodes } from "./review-messages";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";

/** One line of a rejected invoice as the retry form starts it (the device's item, unit and batch, with their names). */
export type RetryLine = {
  index: number; itemId: string; itemUnitId: string; batchId: string | null; itemLabel: string; unitLabel: string;
  /** the item's other units (to correct the unit only) */
  units: { id: string; label: string }[];
  trackBatches: boolean | null;
};

type LineState = { itemId: string; itemUnitId: string; batchId: string | null; itemLabel: string; units: { id: string; label: string }[] };
type Batches = { state: "loading" } | { state: "ok"; track: boolean; batches: BatchOption[] } | { state: "failed" };
type Outcome = { kind: "retried"; invoiceId: string | null; number: string | null; reviewId: string | null; warnings: string[] } | { kind: "discarded" } | { kind: "closed" };

/**
 * The decision on one open POS sync issue, as sync_issue_resolve allows it (the server decides every call; `allowed` hides what it
 * would refuse this member):
 * - rejected: «أعد المحاولة» posts the document again as its uploader, with only the whitelisted corrections of an invoice (each line's
 *   item / unit / batch, the customer, the number), built on the server from the stored device payload; edits not yet sent are guarded
 *   against leaving (LeaveGuard). «استبعد» closes it with a required reason (its money or the drawer may have moved);
 * - review: «اعتمد المراجعة» ('accept', an optional note) only with every right its codes need; otherwise the missing rights and who
 *   holds them. A review is never discarded: its sale is posted.
 * The discard reason and the approval note are separate texts, cleared when their dialog closes, and a retry carries neither (m1).
 */
export function IssueActions(props: {
  open: boolean; companyId: string; issueId: string; docType: IssueDocType; kind: IssueKind; branchId: string; allowed: Allowed;
  conflict: boolean; uploader: string; codesText: string; missing: string[]; holders: string[] | null;
  lines: RetryLine[]; customers: { id: string; label: string; keywords?: string; isCash: boolean }[]; warehouseId: string | null;
  customerId: string | null; customerLabel: string | null; number: string; boardHref: string;
  /** the member may open a sales invoice (a link to it is shown only then: round 1, m11) */
  canOpenInvoice: boolean;
  /** inventory.cost.view: the cost-related retry warning (ZERO_COST) is said only then */
  canViewCost: boolean;
}) {
  const { open, companyId, issueId, docType, kind, branchId, allowed } = props;
  const keepBranch = useKeepBranch();
  const t = useTranslations("sales.posReview");
  const notify = useNotify();
  const te = useTranslations("errors");
  const tc = useTranslations("pos.sync.codes");
  const ui = useUiMessages();
  const router = useRouter();
  const start = (l: RetryLine): LineState => ({ itemId: l.itemId, itemUnitId: l.itemUnitId, batchId: l.batchId, itemLabel: l.itemLabel, units: l.units });
  const [lines, setLines] = useState<LineState[]>(() => props.lines.map(start));
  const [customerId, setCustomerId] = useState<string>(props.customerId ?? "");
  const [number, setNumber] = useState(props.number);
  const [editing, setEditing] = useState<number | null>(null);
  const [batches, setBatches] = useState<Record<number, Batches>>({});
  const [pending, setPending] = useState(false);
  const [error, setError, refusal] = useRefusalError();
  const [outcome, setOutcome] = useState<Outcome | null>(null);
  const [dialog, setDialog] = useState<"discard" | "close" | null>(null);
  const [reason, setReason] = useState("");
  const [note, setNote] = useState("");
  const inFlight = useRef(false);
  const search = useItemSearch(companyId, branchId);

  const changedLine = (l: LineState, i: number) => {
    const o = props.lines[i];
    return l.itemId !== o.itemId || l.itemUnitId !== o.itemUnitId || (l.batchId ?? null) !== (o.batchId ?? null);
  };
  const customerChanged = customerId !== (props.customerId ?? "");
  const numberChanged = number.trim() !== props.number;
  const dirty = open && !outcome && (lines.some(changedLine) || customerChanged || numberChanged);

  async function loadBatches(i: number, itemId: string) {
    if (!props.warehouseId || !itemId) { setBatches((b) => ({ ...b, [i]: { state: "failed" } })); return; }
    setBatches((b) => ({ ...b, [i]: { state: "loading" } }));
    const stock = await fetchItemStock(companyId, itemId, props.warehouseId);
    setBatches((b) => ({ ...b, [i]: stock ? { state: "ok", track: stock.trackBatches, batches: stock.batches } : { state: "failed" } }));
  }

  function edit(i: number) {
    setEditing(i);
    search.setQuery("");
    if (!batches[i] && props.lines[i].trackBatches !== false) void loadBatches(i, lines[i].itemId);
  }

  function setLine(i: number, patch: Partial<LineState>) {
    setLines((ls) => ls.map((l, k) => (k === i ? { ...l, ...patch } : l)));
    setError(null);
  }

  function pick(i: number, item: LookupItem | null) {
    if (!item) return;
    const units = item.units.map((u) => ({ id: u.itemUnitId, label: u.nameAr }));
    const unit = item.matchedItemUnitId ?? item.units.find((u) => u.factor === "1")?.itemUnitId ?? item.units[0]?.itemUnitId ?? "";
    setLine(i, { itemId: item.id, itemUnitId: unit, batchId: null, itemLabel: `${item.nameAr} (${item.code})`, units });
    search.setQuery("");
    void loadBatches(i, item.id);
  }

  function undo(i: number) {
    setLine(i, start(props.lines[i]));
    setBatches((b) => { const n = { ...b }; delete n[i]; return n; });
    setEditing(null);
  }

  function closeDialog() {
    setDialog(null);
    setReason("");
    setNote("");
  }

  async function send(action: "retry" | "discard" | "accept") {
    if (inFlight.current) return;
    inFlight.current = true;
    setPending(true);
    setError(null);
    const edits = action === "retry" && docType === "invoice" && allowed.edit && dirty ? {
      ...(customerChanged ? { customerId: customerId || null } : {}),
      ...(numberChanged ? { number: number.trim() } : {}),
      lines: lines.map((l, index) => ({ index, itemId: l.itemId, itemUnitId: l.itemUnitId, batchId: l.batchId })).filter((_, i) => changedLine(lines[i], i)),
    } : undefined;
    const text = action === "discard" ? reason.trim() : action === "accept" ? note.trim() : "";
    let res: ActionResult<unknown> | undefined;
    try {
      res = await resolveIssueAction({ companyId, issueId, action, ...(text ? { reason: text } : {}), ...(edits ? { edits } : {}) });
    } catch {
      res = undefined;
    }
    inFlight.current = false;
    setPending(false);
    if (res?.ok) {
      const d = (res.data ?? {}) as { invoice_id?: string | null; invoice_number?: string | null; review_issue_id?: string | null; warnings?: unknown };
      // the retry's warnings that are not the review itself (NEGATIVE_STOCK, CLOCK_SKEW, …) are said too (round 1, m8)
      const warnings = retryWarningCodes(Array.isArray(d.warnings) ? d.warnings.map((w) => (w && typeof w === "object" ? (w as { code?: unknown }).code : null)) : [], { costView: props.canViewCost });
      setOutcome(action === "retry" ? { kind: "retried", invoiceId: d.invoice_id ?? null, number: d.invoice_number ?? null, reviewId: d.review_issue_id ?? null, warnings }
        : action === "accept" ? { kind: "closed" } : { kind: "discarded" });
      if (action === "retry") {
        const doc = d.invoice_id && d.invoice_number && props.canOpenInvoice ? { id: d.invoice_id, label: d.invoice_number, href: keepBranch(`/${companyId}/sales/invoices/${d.invoice_id}`) } : ofThisPage(issueId, d.invoice_number ?? t("act.openReview"));
        notify.success(d.invoice_number ? t("act.retriedInvoice", { number: d.invoice_number }) : t("act.retried"));
        if (warnings.length) notify.warning(t("act.retryWarnings", { list: warnings.map((c) => codeText(tc, c, true)).join(" ") }), doc, { op: "retry" });
        if (d.review_issue_id) notify.warning(t("act.retriedReview"), doc, { op: "review", link: { label: t("act.openReview"), href: keepBranch(`/${companyId}/sales/pos-review/${d.review_issue_id}`) } });
      } else notify.success(action === "accept" ? t("act.closed") : t("act.discarded"));
      closeDialog();
      return;
    }
    // its fix travels with it (a closed period, stock short on a retry); a missing right is already said with who can (nav N3)
    setError(resolveMessage(t, te, tc, res), res && !res.ok && res.code !== "INSUFFICIENT_PERMISSION" ? res : null);
    // someone else resolved it meanwhile: read the page again (the decision is then shown as closed)
    if (isNotOpen(res)) { closeDialog(); router.refresh(); }
  }

  if (outcome) {
    return (
      <Card>
        <Stack>
          {outcome.kind === "retried" ? (
            <>
              <Text>{outcome.number ? t("act.retriedInvoice", { number: outcome.number }) : t("act.retried")}</Text>
              {outcome.invoiceId && props.canOpenInvoice ? <Link tap href={keepBranch(`/${companyId}/sales/invoices/${outcome.invoiceId}`)}>{t("detail.openInvoice", { number: outcome.number ?? "" })}</Link> : null}
              {outcome.reviewId ? <Link tap href={keepBranch(`/${companyId}/sales/pos-review/${outcome.reviewId}`)}>{t("act.openReview")}</Link> : null}
            </>
          ) : <Text>{outcome.kind === "closed" ? t("act.closed") : t("act.discarded")}</Text>}
          <Actions><Button href={props.boardHref}>{t("detail.backToBoard")}</Button></Actions>
        </Stack>
      </Card>
    );
  }
  if (!open) return <Alert tone="info">{t("act.readOnly")}</Alert>;

  const batchOptions = (i: number) => {
    const b = batches[i];
    const auto = { value: "", label: t("act.batchAuto") };
    if (!b || b.state !== "ok") return [auto];
    return [auto, ...b.batches.map((x) => ({ value: x.id, label: x.expiryDate ? t("act.batchOption", { batch: x.batchNo, expiry: isoToDisplay(x.expiryDate) }) : t("act.batchOptionNoExpiry", { batch: x.batchNo }) }))];
  };
  const customerOptions = [
    { value: "", label: t("act.noCustomer") },
    ...(props.customerId && !props.customers.some((c) => c.id === props.customerId) ? [{ value: props.customerId, label: props.customerLabel ?? "—" }] : []),
    ...props.customers.filter((c) => !c.isCash).map((c) => ({ value: c.id, label: c.label, keywords: c.keywords })),
  ];

  return (
    <Card>
      <Stack>
        <Heading>{t("act.title")}</Heading>
        <LeaveGuard when={dirty && !pending} messages={ui.leave} />
        <ErrorAlert error={error} refusal={refusal} />
        {kind === "rejected" ? (
          <>
            {props.conflict ? <Alert tone="info">{t("act.conflictOnly")}</Alert> : null}
            {allowed.retry ? <Text>{allowed.edit ? t("act.retryHint", { uploader: props.uploader }) : t("act.retryNoEdits", { uploader: props.uploader })}</Text> : null}
            {allowed.edit ? (
              <Stack>
                <Heading>{t("act.editsTitle")}</Heading>
                {lines.map((l, i) => {
                  const line = i + 1;
                  const unitOptions = l.units.length > 0 ? l.units.map((u) => ({ value: u.id, label: u.label })) : [{ value: l.itemUnitId, label: props.lines[i].unitLabel }];
                  const b = batches[i];
                  const showBatch = editing === i && (b?.state === "ok" ? b.track : props.lines[i].trackBatches === true || b?.state === "loading");
                  return (
                    <Panel key={i} data-testid={`retry-line-${line}`}>
                      <Stack>
                        <Row>
                          <Text><bdi>{t("detail.line", { line, message: l.itemLabel })}</bdi></Text>
                          {changedLine(l, i) ? <Tag>{t("act.changed")}</Tag> : null}
                        </Row>
                        {editing === i ? (
                          <>
                            <ItemPicker label={t("act.pickItem", { line })} hint={t("act.pickHint")} query={search.query} onQueryChange={search.setQuery}
                              options={search.options} onPick={(o) => pick(i, search.byId(o.id))} onEnter={(code) => search.enter(code, (item) => pick(i, item))}
                              loading={search.loading} loadingLabel={t("act.loading")} emptyLabel={t("act.noItem")} countLabel={ui.pickerCount} disabled={pending} />
                            <Row>
                              <Select label={t("act.unit")} value={l.itemUnitId} onChange={(e) => setLine(i, { itemUnitId: e.target.value })} options={unitOptions} disabled={pending} />
                              {showBatch ? (
                                <SearchSelect label={t("act.batch")} messages={ui.select} value={l.batchId ?? ""} onChange={(v) => setLine(i, { batchId: v || null })}
                                  options={batchOptions(i)} disabled={pending || b?.state === "loading"} />
                              ) : null}
                            </Row>
                            {b?.state === "failed" && props.lines[i].trackBatches !== false ? <Text variant="meta">{t("act.batchUnavailable")}</Text> : null}
                          </>
                        ) : null}
                        <Actions>
                          {editing !== i ? <Button variant="ghost" onClick={() => edit(i)} disabled={pending} aria-label={t("act.changeOf", { line })}>{t("act.change")}</Button> : null}
                          {changedLine(l, i) ? <Button variant="ghost" onClick={() => undo(i)} disabled={pending} aria-label={t("act.undoOf", { line })}>{t("act.undo")}</Button> : null}
                        </Actions>
                      </Stack>
                    </Panel>
                  );
                })}
                <Row>
                  <SearchSelect label={t("act.customer")} messages={ui.select} value={customerId} onChange={(v) => { setCustomerId(v); setError(null); }} options={customerOptions} disabled={pending} />
                  <TextInput label={t("act.number")} value={number} dir="ltr" autoComplete="off" onChange={(e) => { setNumber(e.target.value); setError(null); }} disabled={pending} />
                </Row>
              </Stack>
            ) : null}
            <Actions>
              {allowed.retry ? <Button variant="primary" pending={pending} onClick={() => void send("retry")}>{t("act.retry")}</Button> : null}
              {allowed.discard ? <Button variant="danger" disabled={pending} onClick={() => { setError(null); setDialog("discard"); }}>{t("act.discard")}</Button> : null}
            </Actions>
          </>
        ) : allowed.close ? (
          <Actions><Button variant="primary" onClick={() => { setError(null); setDialog("close"); }}>{t("act.close")}</Button></Actions>
        ) : (
          <Alert tone="info">
            {t("act.cannotClose", { perms: props.missing.join("، ") })}{" "}
            {props.holders === null ? null : props.holders.length > 0 ? t("act.whoCan", { names: props.holders.join("، ") }) : t("act.noOneCan")}
          </Alert>
        )}
      </Stack>
      <ConfirmDialog open={dialog === "discard"} title={t("act.discardTitle")} tone="danger" onClose={closeDialog} onConfirm={() => void send("discard")}
        confirmLabel={t("act.discard")} cancelLabel={t("act.cancel")} pending={pending} notices={<ErrorAlert error={error} refusal={refusal} />} stall={{ message: ui.stalled }}
        reason={{ label: t("act.discardReason"), hint: t("act.discardReasonHint"), value: reason, onChange: setReason, required: allowed.reasonRequired }}>
        <Text>{docType === "invoice" ? t("act.discardInvoiceBody") : docType === "shift" || docType === "shift_close" ? t("act.discardShiftBody") : t("act.discardBody")}</Text>
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "close"} title={t("act.closeTitle")} onClose={closeDialog} onConfirm={() => void send("accept")}
        confirmLabel={t("act.close")} cancelLabel={t("act.cancel")} pending={pending} notices={<ErrorAlert error={error} refusal={refusal} />} stall={{ message: ui.stalled }}
        reason={{ label: t("act.closeNote"), hint: t("act.discardReasonHint"), value: note, onChange: setNote }}>
        <Text>{t("act.closeBody", { codes: props.codesText })}</Text>
      </ConfirmDialog>
    </Card>
  );
}
