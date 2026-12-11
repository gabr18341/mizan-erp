"use client";

import { useTranslations } from "next-intl";
import dynamic from "next/dynamic";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { KeyboardEvent as ReactKeyboardEvent } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { Link } from "@/components/ui/Link";
import { CellInput, TextInput } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { DescriptionList, List, ListItem } from "@/components/ui/List";
import { ConnectionBar, PosPanel, PosShell, QuickGrid, TotalDisplay } from "@/components/ui/Pos";
import { LiveStatus } from "@/components/ui/states";
import { Heading, Text } from "@/components/ui/text";
import { createPosClient, normalizeDigits, PosError } from "@/pos/client-service";
import type { CartLine, ReviewFlag } from "@/pos/client-service";
import { getMeta } from "@/pos/local-repository";
import { cachedLogo } from "@/pos/logo-cache";
import { printHtml } from "@/pos/print/print-frame";
import { money, qty as fmtQty, receiptFooter } from "@/pos/print/receipt-core";
import type { ReceiptData, ReceiptLabels } from "@/pos/print/receipt-core";
import { receipt58 } from "@/pos/print/receipt58";
import { receipt80 } from "@/pos/print/receipt80";
import type { Terminal, TerminalStatus } from "@/pos/terminal";
import type { CashCounter, HeldCart, LocalItem, LocalShift, LocalUser, PosCommon, PosInvoice, PosPayment, ServerPermission } from "@/pos/types";
import { markAutoReload, mayAutoReload, AFTER_SALE_MS } from "@/pos/reload-guard";
import { zReport } from "@/pos/z-report";
import type { ZReport } from "@/pos/z-report";
import { useMemberLabel } from "./member-label";
import { ParkedMovements } from "./PosParked";
import { connectionState } from "./connection-state";
import { receiptWidth } from "./receipt-width";
import { ApproveDiscount, CashDialog, CloseShiftDialog, CustomerDialog, DiscountDialog, OpenShiftDialog, PayDialog, SyncIssuesDialog, ZDialog } from "./PosDialogs";

type Open = null | "pay" | "discount" | "customer" | "cash" | "close" | "held" | "issues" | "handover";
// the hand-over dialog is opened once a shift: its own chunk, loaded when the cashier asks for it
const HandOverDialog = dynamic(() => import("./PosHandOver").then((m) => m.HandOverDialog));
type Pending = { kind: "discount"; lineId: string | null; pct: string } | { kind: "credit"; payments: PosPayment[] };
const DAY = 86_400_000;
const GRACE = 3 * DAY;

export function PosTill({ terminal, status, cashierMemberId, onSignOut, startWithHandOver = false }: {
  /** O41: the till's cashier is the account signed in on the device; onSignOut signs that account out (false = it failed) */
  terminal: Terminal; status: TerminalStatus; cashierMemberId: string; onSignOut: () => Promise<boolean>;
  /** opened from the lock's «اخرج لتدخل بحساب آخر» (round 1, D1): the hand-over at once */
  startWithHandOver?: boolean;
}) {
  const t = useTranslations("pos");
  const db = terminal.db;
  const memberLabel = useMemberLabel();
  const scanRef = useRef<HTMLInputElement>(null);
  const namesRef = useRef<Record<string, string>>({});
  const [, setVersion] = useState(0);
  const bump = () => setVersion((v) => v + 1);
  const [message, setMessage] = useState("");
  const [open, setOpen] = useState<Open>(startWithHandOver ? "handover" : null);
  const [approval, setApproval] = useState<Pending | null>(null);
  const [shift, setShift] = useState<LocalShift | null | undefined>(undefined);
  const [z, setZ] = useState<ZReport | null>(null);
  const [selected, setSelected] = useState<string | null>(null);
  const [results, setResults] = useState<LocalItem[]>([]);
  const [held, setHeld] = useState<HeldCart[]>([]);
  const [lastInvoice, setLastInvoice] = useState<PosInvoice | null>(null);
  const [lastSaleAt, setLastSaleAt] = useState<number | null>(null);
  /** the shift was closed as the hand-over's first step: the hand-over comes back once the Z report is closed */
  const [handingOver, setHandingOver] = useState(startWithHandOver);
  const [info, setInfo] = useState<{ users: LocalUser[]; counters: CashCounter[]; terminal?: PosCommon["terminal"]; company?: PosCommon["company"]; branch?: PosCommon["branch"];
    subscriptionEndsAt?: string | null; rateAt?: string; quick: { id: string; item_id: string; item_unit_id: string | null; label: string | null }[]; customerName: string | null }>({ users: [], counters: [], quick: [], customerName: null });

  const labels: ReceiptLabels = useMemo(() => ({
    invoice: t("receipt.invoice"), date: t("receipt.date"), cashier: t("receipt.cashier"), customer: t("receipt.customer"), qty: t("receipt.qty"),
    price: t("receipt.price"), total: t("receipt.total"), subtotal: t("receipt.subtotal"), discount: t("receipt.discount"), tax: t("receipt.tax"),
    change: t("receipt.change"), scan: t("receipt.scan"), thanks: t("receipt.thanks"), currency: t("currency"),
    methods: { cash: t("methods.cash"), bank: t("methods.bank"), credit: t("methods.credit"), cash_usd: t("methods.cash_usd") },
  }), [t]);

  const receiptOf = useCallback(async (invoice: PosInvoice): Promise<ReceiptData> => {
    const [company, branch, users, customer, logo] = await Promise.all([
      getMeta<PosCommon["company"]>(db, "company"), getMeta<PosCommon["branch"]>(db, "branch"), db.users.toArray(),
      invoice.customer_id ? db.customers.get(invoice.customer_id) : undefined,
      cachedLogo(db), // Task 6: the device's copy (printed offline too); null = none, or a value that is not a safe image
    ]);
    const when = new Intl.DateTimeFormat("en-GB", { timeZone: company?.timezone ?? "Africa/Khartoum", dateStyle: "short", timeStyle: "short" })
      .format(new Date(invoice.client_created_at));
    return {
      invoice, company: company?.name ?? "", branch: { name: branch?.name_ar ?? "", address: branch?.address ?? null, phone: branch?.phone ?? null },
      cashier: memberLabel(users.find((u) => u.member_id === invoice.cashier_member_id)), customer: customer && !customer.is_cash_customer ? customer.name : null,
      names: { ...namesRef.current }, shareUrl: `${window.location.origin}/share/${invoice.share_token}`, printedAt: when, labels,
      lang: document.documentElement.lang === "en" ? "en" : "ar", logo,
    };
  }, [db, labels, memberLabel]);

  const printInvoice = useCallback(async (invoice: PosInvoice) => {
    const data = await receiptOf(invoice);
    const [receipt, branch, legacy] = await Promise.all([db.settings.get("receipt"), db.settings.get("branch"), db.settings.get("receipt_width")]);
    const width = receiptWidth({ receipt: receipt?.value, branch: branch?.value, receipt_width: legacy?.value });
    const printed = { ...data, footer: receiptFooter(receipt?.value) };
    await printHtml(width === 58 ? receipt58(printed) : receipt80(printed));
  }, [db, receiptOf]);

  const pos = useMemo(() => createPosClient({ db, cashierMemberId, print: printInvoice }), [db, cashierMemberId, printInvoice]);

  const focusScan = () => setTimeout(() => scanRef.current?.focus(), 30);

  // the cached reference data the screen shows (read again whenever a bootstrap or delta changed it)
  const dataVersion = status.dataVersion;
  useEffect(() => {
    void (async () => {
      const [users, term, company, branch, ends, rate, quick, current, counters] = await Promise.all([
        db.users.toArray(), getMeta<PosCommon["terminal"]>(db, "terminal"), getMeta<PosCommon["company"]>(db, "company"),
        getMeta<PosCommon["branch"]>(db, "branch"), getMeta<string | null>(db, "subscriptionEndsAt"), db.rates.get("USD"),
        db.quickButtons.orderBy("position").toArray(), pos.currentShift(), pos.cashCounters(),
      ]);
      setInfo((i) => ({ ...i, users, counters, terminal: term, company, branch, subscriptionEndsAt: ends, rateAt: rate?.effective_at, quick }));
      setShift(current ?? null);
      setHeld(await db.held.toArray());
    })();
  }, [db, pos, dataVersion]);

  useEffect(() => {
    if (shift) focusScan();
  }, [shift]);

  const lines = pos.lines();
  let totals = null;
  try {
    totals = pos.totals();
  } catch {
    totals = null;
  }

  const remember = (l: CartLine | null) => {
    if (l) {
      namesRef.current[l.item_unit_id] = l.name_ar;
      setSelected(l.id);
    }
  };

  async function scan(raw: string) {
    const code = normalizeDigits(raw.trim());
    if (!code) return;
    const line = await pos.addByBarcode(code);
    if (line) {
      remember(line);
      setResults([]);
      setMessage("");
      if (scanRef.current) scanRef.current.value = "";
      bump();
      return;
    }
    // not a barcode: the item code, then the name
    const byCode = await db.items.where("code").equalsIgnoreCase(code).first();
    const found = byCode ? [byCode] : (await db.items.filter((i) => i.is_active && i.name_ar.includes(code)).limit(8).toArray());
    if (found.length === 1) return pick(found[0]);
    setResults(found);
    setMessage(found.length === 0 ? t("notFound", { code }) : "");
  }

  async function pick(item: LocalItem, unitId?: string) {
    const unit = unitId ?? item.units.find((u) => u.unit_id === item.base_unit_id)?.id ?? item.units[0]?.id;
    const bc = unit ? await db.barcodes.where("item_id").equals(item.id).filter((b) => b.item_unit_id === unit).first() : undefined;
    const line = bc ? await pos.addByBarcode(bc.barcode) : null;
    if (!line) {
      setMessage(t("noBarcode", { name: item.name_ar }));
      return;
    }
    remember(line);
    setResults([]);
    setMessage("");
    if (scanRef.current) scanRef.current.value = "";
    bump();
    focusScan();
  }

  // a scan still reading IndexedDB: F12 / F4 pressed right after the scanner's Enter wait for it (the line is there when they act)
  const scanning = useRef<Promise<void>>(Promise.resolve());
  function onScanKey(e: ReactKeyboardEvent<HTMLInputElement>) {
    if (e.key !== "Enter") return;
    e.preventDefault();
    scanning.current = scan(e.currentTarget.value).catch(() => {});
  }

  // keyboard: F1 search, F2 customer, F4 discount, F8 hold, F12 pay (PRD 04 §5.2)
  const keys = useRef<(e: KeyboardEvent) => void>(() => {});
  keys.current = (e: KeyboardEvent) => {
    if (!["F1", "F2", "F4", "F8", "F12"].includes(e.key) || e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
    // the browser keeps its keys (help, devtools…) whenever the till does not act on them: in a dialog, before the shift opens (E4-M4)
    if (open || approval || z || !shift) return;
    e.preventDefault();
    if (e.key === "F1") focusScan();
    if (e.key === "F2") setOpen("customer");
    if (e.key === "F4") void scanning.current.then(() => { if (pos.lines().length > 0) setOpen("discount"); });
    if (e.key === "F8") void scanning.current.then(hold);
    if (e.key === "F12") void scanning.current.then(() => { if (pos.lines().length > 0) setOpen("pay"); });
  };
  useEffect(() => {
    const h = (e: KeyboardEvent) => keys.current(e);
    window.addEventListener("keydown", h);
    return () => window.removeEventListener("keydown", h);
  }, []);

  async function hold() {
    if (pos.lines().length === 0) return;
    await pos.hold();
    setHeld(await db.held.toArray());
    setInfo((i) => ({ ...i, customerName: null }));
    setMessage(t("held"));
    bump();
    focusScan();
  }

  async function resume(id: string) {
    if (lines.length > 0) await pos.hold();
    await pos.resume(id);
    for (const l of pos.lines()) namesRef.current[l.item_unit_id] = l.name_ar;
    const cid = pos.customerId();
    const c = cid ? await db.customers.get(cid) : undefined;
    setInfo((i) => ({ ...i, customerName: c && !c.is_cash_customer ? c.name : null }));
    setHeld(await db.held.toArray());
    setOpen(null);
    bump();
    focusScan();
  }

  /** "will be reviewed by the manager: the discount, the credit over the limit" (an approval given on this device, always reviewed) */
  function reviewNote(flags: ReviewFlag[]): string {
    return flags.length === 0 ? "" : t("review.note", { what: flags.map((f) => t(`review.${f}`)).join(t("review.separator")) });
  }

  /** true = sold; false = it waits for a supervisor's credit approval (the approval dialog is open) */
  async function pay(payments: PosPayment[]): Promise<boolean> {
    let invoice: PosInvoice;
    try {
      invoice = await pos.checkout(payments);
    } catch (e) {
      if (e instanceof PosError && e.code === "CREDIT_APPROVAL_REQUIRED") {
        setOpen(null);
        setApproval({ kind: "credit", payments });
        return false;
      }
      throw e;
    }
    setLastInvoice(invoice);
    setLastSaleAt(Date.now());
    setInfo((i) => ({ ...i, customerName: null }));
    setSelected(null);
    const sold = Number(invoice.change_due) > 0 ? t("soldChange", { number: invoice.number, change: money(invoice.change_due) }) : t("sold", { number: invoice.number });
    const note = reviewNote(pos.lastReviewFlags());
    setMessage(note ? `${sold} — ${note}` : sold);
    terminal.afterSave();
    bump();
    return true;
  }

  function errorText(e: unknown): string {
    return e instanceof PosError && t.has(`errors.${e.code}`) ? t(`errors.${e.code}`) : t("errors.other");
  }

  // a new build is on the server: reload when the till is idle (no line in the sale, no dialog), not while the last sale's change is
  // on screen, and never in a loop (reload-guard); otherwise the banner's «reload now» button
  const idle = lines.length === 0 && !open && !approval && !z;
  useEffect(() => {
    if (!status.updateReady || !idle) return;
    const tryReload = () => {
      if (navigator.onLine && mayAutoReload(window.sessionStorage, Date.now(), lastSaleAt)) {
        markAutoReload(window.sessionStorage, Date.now());
        window.location.reload();
      }
    };
    const wait = lastSaleAt === null ? 0 : Math.max(0, lastSaleAt + AFTER_SALE_MS - Date.now());
    const timer = setTimeout(tryReload, wait);
    return () => clearTimeout(timer);
  }, [status.updateReady, idle, lastSaleAt]);

  const subscriptionOver = info.subscriptionEndsAt ? Date.now() > new Date(info.subscriptionEndsAt).getTime() + GRACE : false;
  const rateStale = info.rateAt ? Date.now() - new Date(info.rateAt).getTime() > DAY : false;
  const cashier = info.users.find((u) => u.member_id === cashierMemberId);
  // the back office's POS review board, for a cashier who resolves the device's documents there (pos.sync.resolve; the page decides)
  const reviewHref = cashier?.permissions.includes("pos.sync.resolve") && info.company ? `/${info.company.id}/sales/pos-review` : null;
  // who may approve on this device: another member with the right, pos.use and a POS PIN; those without a POS PIN are named
  const approvalPerm: ServerPermission = approval?.kind === "credit" ? "sales.credit.override" : "sales.discount.approve";
  const holders = info.users.filter((u) => u.member_id !== cashierMemberId && u.permissions.includes("pos.use") && u.permissions.includes(approvalPerm));
  const approvers = holders.filter((u) => u.pos_pin_hash);
  const withoutPin = holders.filter((u) => !u.pos_pin_hash);
  const cartReview = reviewNote(pos.reviewFlags());
  const { waiting, tone } = connectionState(status);
  const connText = !status.online ? t("conn.offline", { count: waiting })
    : waiting > 0 ? t("conn.syncing", { count: waiting }) : t("conn.online");

  const bar = (
    <ConnectionBar tone={tone} title={`${info.terminal?.name ?? ""} · ${memberLabel(cashier)}`}
      action={<Button variant="ghost" onClick={() => setOpen("handover")}>{t("handOver.action")}</Button>}>
      {connText}
      {status.rejected > 0 ? ` · ${t("conn.rejected", { count: status.rejected })}` : ""}
      {status.stopped && t.has(`openErrors.${status.stopped}`) ? ` · ${t(`openErrors.${status.stopped}`)}` : ""}
      {status.review > 0 ? ` · ${t("conn.review", { count: status.review })}` : ""}
      {status.stopped === "NOT_AUTHENTICATED" ? <> · <Link href={`/login${typeof window === "undefined" ? "" : `?next=${encodeURIComponent(window.location.pathname)}`}`}>{t("signInAgain")}</Link></> : null}
      {status.rejected > 0 || status.review > 0 ? <> · <Button variant="ghost" onClick={() => setOpen("issues")}>{t("conn.details")}</Button></> : null}
      {(status.rejected > 0 || status.review > 0) && reviewHref ? <> · <Link href={reviewHref} newTab>{t("openReview")}</Link></> : null}
    </ConnectionBar>
  );

  const main = (
    <Stack>
      {subscriptionOver ? <Banner tone="error">{t("subscriptionEnded")}</Banner> : null}
      <ParkedMovements terminal={terminal} status={status} />
      {/* O41: a supervisor closed this shift online (or its open was discarded): the till learned it from the server */}
      {status.shiftClosedRemotely ? (
        <Banner tone="info" action={<Button onClick={() => terminal.dismissShiftClosed()}>{t("dismiss")}</Button>}>{t("shiftClosedRemotely")}</Banner>
      ) : null}
      {rateStale ? <Banner tone="warn">{t("rateStale")}</Banner> : null}
      {status.updateReady ? <Banner tone="info" action={<Button onClick={() => window.location.reload()}>{t("update.now")}</Button>}>{t("update.ready")}</Banner> : null}
      {status.persisted === false ? <Banner tone="warn">{t("storageNotPersisted")}</Banner> : null}
      {status.stuck ? (
        <Banner tone="warn" action={<>
          <Button onClick={() => void terminal.retry()}>{t("stuck.retry")}</Button>
          {/* the shift the server holds is resolved on the review board: open it for a cashier who may (C9, nav N3) */}
          {status.stuck.code === "SHIFT_HELD" && reviewHref ? <Link href={reviewHref} newTab>{t("openReview")}</Link> : null}
        </>}>
          {`${status.stuck.number ? t("stuck.which", { number: status.stuck.number }) : ""}${t(`stuck.${status.stuck.code}`)}`}
        </Banner>
      ) : null}
      <TextInput ref={scanRef} label={t("scan")} autoComplete="off" onKeyDown={onScanKey} disabled={!shift} enterKeyHint="enter"
        onBlur={(e) => { if (!e.relatedTarget && shift && !open && !approval && !z) focusScan(); }} />
      <LiveStatus>{message}</LiveStatus>
      {results.length > 0 ? (
        <List variant="results">
          {results.map((r) => (
            <ListItem key={r.id}><Button variant="ghost" onClick={() => void pick(r)}>{`${r.code} — ${r.name_ar}`}</Button></ListItem>
          ))}
        </List>
      ) : null}
      <QuickGrid label={t("quick")} items={info.quick.map((q) => ({ id: q.id, label: q.label ?? "", onPick: () => void db.items.get(q.item_id).then((i) => i && pick(i, q.item_unit_id ?? undefined)) }))} />
      <DataTable<CartLine>
        label={t("lines.label")}
        rows={lines}
        rowKey={(l) => l.id}
        columns={[
          { key: "name", header: t("lines.item"), kind: "name", cell: (l) => l.name_ar },
          { key: "qty", header: t("lines.qty"), kind: "num", cell: (l) => (
            <CellInput key={`${l.id}:${l.qty}`} label={t("lines.qtyOf", { name: l.name_ar })} defaultValue={fmtQty(l.qty)} inputMode="decimal" dir="ltr"
              onFocus={() => setSelected(l.id)}
              onBlur={(e) => commitQty(l, e.currentTarget.value)}
              onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); commitQty(l, e.currentTarget.value); focusScan(); } }} />
          ) },
          { key: "price", header: t("lines.price"), kind: "num", cell: (l) => (l.needs_price ? (
            <CellInput label={t("lines.priceOf", { name: l.name_ar })} inputMode="decimal" dir="ltr" invalid
              onBlur={(e) => void commitPrice(l, e.currentTarget.value)} />
          ) : money(l.unit_price)) },
          { key: "discount", header: t("lines.discount"), kind: "num", cell: (l) => (l.discount_pct ? `${l.discount_pct}%` : "") },
          { key: "total", header: t("lines.total"), kind: "num", cell: (_l, i) => (totals ? money(totals.rows[i].lineTotal) : "") },
          { key: "remove", header: t("lines.actions"), kind: "actions", cell: (l) => (
            <Button variant="ghost" aria-label={t("lines.remove", { name: l.name_ar })} onClick={() => { pos.removeLine(l.id); bump(); focusScan(); }}>{t("lines.removeShort")}</Button>
          ) },
        ]}
      />
      {lines.length === 0 ? <Text variant="meta">{t("lines.empty")}</Text> : null}
    </Stack>
  );

  function commitQty(l: CartLine, raw: string) {
    const v = normalizeDigits(raw.trim());
    if (v === fmtQty(l.qty)) return;
    try {
      pos.setQty(l.id, v);
      setMessage("");
    } catch (e) {
      setMessage(errorText(e));
    }
    bump();
  }

  async function commitPrice(l: CartLine, raw: string) {
    const v = normalizeDigits(raw.trim());
    if (!v) return;
    try {
      await pos.setPrice(l.id, v);
      setMessage(reviewNote(pos.reviewFlags()));
    } catch (e) {
      setMessage(errorText(e));
    }
    bump();
  }

  const side = (
    <>
      <TotalDisplay label={t("total")} value={totals ? money(totals.total) : "0.00"} testId="pos-total"
        sub={info.customerName ? t("customerIs", { name: info.customerName }) : t("cashCustomer")} />
      {totals ? (
        <DescriptionList items={[
          { term: t("receipt.subtotal"), value: money(totals.subtotal) },
          { term: t("receipt.discount"), value: money(totals.discountTotal) },
          { term: t("receipt.tax"), value: money(totals.taxTotal) },
        ]} />
      ) : null}
      {cartReview ? <Text variant="meta">{cartReview}</Text> : null}
      <PosPanel>
        <Button variant="primary" block disabled={lines.length === 0 || !shift} onClick={() => setOpen("pay")}>{t("actions.pay")}</Button>
        <Row>
          <Button disabled={lines.length === 0} onClick={() => setOpen("discount")}>{t("actions.discount")}</Button>
          <Button disabled={!shift} onClick={() => setOpen("customer")}>{t("actions.customer")}</Button>
          <Button disabled={lines.length === 0} onClick={() => void hold()}>{t("actions.hold")}</Button>
        </Row>
      </PosPanel>
      {held.length > 0 ? (
        <PosPanel>
          <Heading>{t("heldCarts")}</Heading>
          <List>
            {held.map((h) => (
              <ListItem key={h.id}>
                <Button variant="ghost" onClick={() => void resume(h.id)}>
                  {t("resume", { time: new Date(h.saved_at).toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit" }) })}
                </Button>
              </ListItem>
            ))}
          </List>
        </PosPanel>
      ) : null}
      <PosPanel>
        <Heading>{t("drawer")}</Heading>
        <Row>
          <Button disabled={!shift} onClick={() => setOpen("cash")}>{t("actions.cash")}</Button>
          <Button disabled={!shift} onClick={() => setOpen("close")}>{t("actions.close")}</Button>
          <Button disabled={!lastInvoice} onClick={() => lastInvoice && void printInvoice(lastInvoice)}>{t("actions.reprint")}</Button>
        </Row>
      </PosPanel>
    </>
  );

  return (
    <>
      <PosShell label={t("title")} bar={bar} main={main} side={side} />
      <OpenShiftDialog open={shift === null && !z && !handingOver} onHandOver={() => { setHandingOver(true); setOpen("handover"); }} onOpen={async (cash) => {
        try {
          const doc = await pos.openShift(cash);
          setShift({ ...doc, status: "open" });
          terminal.dismissShiftClosed();
        } catch (e) {
          // the device took over the server's open shift meanwhile (its storage had been lost): continue that one
          if (e instanceof PosError && e.code === "SHIFT_OPEN") return setShift((await pos.currentShift()) ?? null);
          throw e;
        }
        terminal.afterSave();
        terminal.shiftOpened();
      }} errorText={errorText} />
      {open === "pay" ? (
        <PayDialog open={open === "pay"} total={totals?.total ?? "0"} hasCustomer={!!info.customerName} onClose={() => { setOpen(null); focusScan(); }}
          onPay={async (p) => { if (await pay(p)) { setOpen(null); focusScan(); } }} errorText={errorText} />
      ) : null}
      {open === "discount" ? (
        <DiscountDialog open={open === "discount"} line={lines.find((l) => l.id === selected) ?? null} onClose={() => { setOpen(null); focusScan(); }}
          onApply={async (lineId, pct) => {
            const r = await pos.applyDiscount(lineId, pct);
            if (r.ok) { setOpen(null); setMessage(r.review ? reviewNote(pos.reviewFlags()) : ""); bump(); focusScan(); return null; }
            if (r.reason === "APPROVAL_REQUIRED") { setOpen(null); setApproval({ kind: "discount", lineId, pct }); return null; }
            return t(`discountErrors.${r.reason}`);
          }} />
      ) : null}
      {approval !== null ? (
        <ApproveDiscount open={approval !== null} kind={approval.kind} approvers={approvers} withoutPin={withoutPin} db={db}
          onClose={() => { setApproval(null); focusScan(); }}
          onApproved={async (approverMemberId) => {
            if (!approval) return t("errors.other");
            if (approval.kind === "credit") {
              const c = await pos.approveCredit(approverMemberId);
              if (!c.ok) return c.reason === "APPROVAL_REQUIRED" ? t("approval.notAllowed") : t(`discountErrors.${c.reason}`);
              try {
                await pay(approval.payments);
              } catch (e) {
                return errorText(e);
              }
              setApproval(null);
              focusScan();
              return null;
            }
            const r = await pos.applyDiscount(approval.lineId, approval.pct, { approverMemberId });
            if (!r.ok) return r.reason === "APPROVAL_REQUIRED" ? t("approval.notAllowed") : t(`discountErrors.${r.reason}`);
            setApproval(null);
            setMessage(reviewNote(pos.reviewFlags()));
            bump();
            focusScan();
            return null;
          }} />
      ) : null}
      {open === "customer" ? (
        <CustomerDialog open={open === "customer"} db={db} onClose={() => { setOpen(null); focusScan(); }}
          onPick={async (c) => { await pos.setCustomer(c ? c.id : null); setInfo((i) => ({ ...i, customerName: c && !c.is_cash_customer ? c.name : null })); setOpen(null); bump(); focusScan(); }} />
      ) : null}
      {open === "cash" ? (
        <CashDialog open={open === "cash"} counters={info.counters} onClose={() => { setOpen(null); focusScan(); }} errorText={errorText}
          onRefresh={() => void terminal.refresh()}
          onSave={async (kind, amount, counter, reason) => { await pos.cashMovement(kind, amount, counter, reason); terminal.afterSave(); setOpen(null); setMessage(t("cashSaved")); focusScan(); }} />
      ) : null}
      {open === "close" ? (
        <CloseShiftDialog open={open === "close"} onClose={() => { setOpen(handingOver ? "handover" : null); focusScan(); }} errorText={errorText}
          onCloseShift={async (counted) => {
            const current = shift;
            await pos.closeShift(counted);
            terminal.afterSave();
            setOpen(null);
            if (current) setZ(await zReport(db, current.client_uuid));
            setShift(null);
          }} />
      ) : null}
      <ZDialog report={z} logo={() => cachedLogo(db)} onClose={() => {
        setZ(null);
        if (handingOver) setOpen("handover");
      }} />
      {open === "handover" ? (
        <HandOverDialog online={status.online} shiftOpen={!!shift} unsent={status.unsent} syncing={status.syncing} reviewHref={reviewHref}
          held={!!status.held} stuck={status.stuck?.code ?? null} heldCarts={status.heldCarts}
          shiftsHref={info.company ? `/${info.company.id}/sales/pos-shifts` : null}
          onCloseShift={() => { setHandingOver(true); setOpen("close"); }}
          onUpload={() => terminal.retry()}
          onRecheck={() => terminal.refresh()}
          onSignOut={onSignOut}
          onClose={() => { setHandingOver(false); setOpen(null); focusScan(); }} />
      ) : null}
      <SyncIssuesDialog open={open === "issues"} db={db} onClose={() => { setOpen(null); focusScan(); }} />
    </>
  );
}
