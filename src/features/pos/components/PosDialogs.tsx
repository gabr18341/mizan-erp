"use client";

import { useTranslations } from "next-intl";
import { useEffect, useMemo, useRef, useState } from "react";
import type { FormEvent } from "react";
import { ApprovalDialog } from "@/components/ui/ApprovalDialog";
import { Button } from "@/components/ui/Button";
import { Dialog } from "@/components/ui/Dialog";
import { FormDialog } from "@/components/ui/dialogs";
import { Alert } from "@/components/ui/Alert";
import { TextInput } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { DescriptionList, List, ListItem } from "@/components/ui/List";
import { PosChoices, PosPayFigure } from "@/components/ui/Pos";
import { Text } from "@/components/ui/text";
import type { PosDb } from "@/pos/local-repository";
import { bankFill, EMPTY_FORM, previewPayment, typedAmount } from "@/pos/payment";
import type { PayContext, PayForm } from "@/pos/payment";
import { createPinGuard } from "@/pos/pin";
import { printHtml } from "@/pos/print/print-frame";
import { money } from "@/pos/print/receipt-core";
import { zHtml } from "@/pos/print/z";
import type { OutboxRow } from "@/pos/local-repository";
import { syncCodeKey } from "@/pos/protocol";
import type { CashCounter, LocalCustomer, LocalUser, PosInvoice, PosPayment } from "@/pos/types";
import type { ZReport } from "@/pos/z-report";
import { useMemberLabel } from "./member-label";

type ErrorText = (e: unknown) => string;

/** A typed amount (Arabic digits too) as an ASCII decimal, "" when empty, null when it is not an amount. */
const amount = typedAmount;

/** Runs an async submit with a busy state and the error it throws shown in the dialog. */
function useSubmit(errorText: ErrorText) {
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  async function run(fn: () => Promise<unknown>) {
    setPending(true);
    setError(null);
    try {
      await fn();
    } catch (e) {
      setError(errorText(e));
    } finally {
      setPending(false);
    }
  }
  return { pending, error, setError, run };
}

/**
 * onHandOver (N4b round 2): a cashier who closed the shift is not forced to open another one: the dialog's second button is
 * «سلّم الوردية / خروج», which opens the hand-over (upload, sign out). Escape does nothing here (M6): an Escape meant for something else
 * never starts a hand-over. lastClose (M6, owner decision 6): the cash counted at this terminal's last close on this device, filled in and
 * selected (typing replaces it); null = not known on this device, the field starts empty.
 */
export function OpenShiftDialog({ open, onOpen, errorText, onHandOver, lastClose = null }: {
  open: boolean; onOpen: (cash: string) => Promise<void>; errorText: ErrorText; onHandOver?: () => void; lastClose?: string | null;
}) {
  const t = useTranslations("pos");
  const [cash, setCash] = useState("");
  const s = useSubmit(errorText);
  const field = useRef<HTMLInputElement>(null);
  // the last close arrives after the dialog opened (read from the device's storage): filled in once, selected so a typed amount replaces it
  const filled = useRef<string | null>(null);
  useEffect(() => {
    if (!open) { filled.current = null; return; }
    if (lastClose === null || filled.current !== null) return;
    filled.current = lastClose;
    setCash((typed) => (typed === "" ? lastClose : typed)); // never over an amount the cashier already typed
    setTimeout(() => { if (document.activeElement === field.current) field.current?.select(); }, 0);
  }, [open, lastClose]);
  function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const v = amount(cash);
    if (v === null) return s.setError(t("errors.INVALID_AMOUNT"));
    void s.run(async () => { await onOpen(v === "" ? "0" : v); setCash(""); });
  }
  return (
    // the native dialog also reports a close when the till closed it (the shift is open: open=false): only a close the cashier asked for,
    // while the dialog is shown, is the hand-over (otherwise every opened shift went straight into the hand-over)
    <FormDialog open={open} title={t("shift.openTitle")} onClose={() => { if (open) onHandOver?.(); }} onSubmit={submit} pending={s.pending} error={s.error}
      submitLabel={t("shift.open")} cancelLabel={onHandOver ? t("handOver.action") : t("cancel")} headerClose={false} escapeCloses={false}>
      <TextInput ref={field} label={t("shift.opening")} inputMode="decimal" dir="ltr" value={cash} onChange={(e) => setCash(e.target.value)}
        onFocus={(e) => e.currentTarget.select()} data-autofocus=""
        hint={lastClose !== null ? t("shift.lastClose", { amount: money(lastClose) }) : undefined} />
    </FormDialog>
  );
}

/** «فلان — الرصيد X من حد Y»: what a cashier needs to sell on credit to them (balance and limit; no limit = the balance alone). */
function useCustomerLine() {
  const t = useTranslations("pos");
  return (c: LocalCustomer) => c.credit_limit === null
    ? t("customer.rowNoLimit", { name: c.name, balance: money(c.balance) })
    : t("customer.row", { name: c.name, balance: money(c.balance), limit: money(c.credit_limit) });
}

/** The customers on the device matching a search (name, phone or exact code): the customer dialog and «آجل» in the pay dialog. */
function CustomerSearch({ db, onPick, focusFirst, cash }: { db: PosDb; onPick: (c: LocalCustomer | null) => void; focusFirst?: boolean; cash?: boolean }) {
  const t = useTranslations("pos");
  const line = useCustomerLine();
  const [q, setQ] = useState("");
  const [rows, setRows] = useState<LocalCustomer[]>([]);
  useEffect(() => {
    const term = q.trim();
    void db.customers.filter((c) => c.is_active && !c.is_cash_customer && (!term || c.name.includes(term) || (c.phone ?? "").includes(term) || (c.code ?? "") === term))
      .limit(20).toArray().then(setRows);
  }, [q, db]);
  return (
    <Stack>
      <TextInput label={t("customer.search")} value={q} onChange={(e) => setQ(e.target.value)} autoComplete="off" type="search"
        {...(focusFirst ? { "data-autofocus": "" } : {})} />
      {cash ? <Button onClick={() => onPick(null)}>{t("cashCustomer")}</Button> : null}
      {rows.length === 0 ? <Text variant="meta">{t("customer.none")}</Text> : (
        <List variant="results">
          {rows.map((c) => (
            <ListItem key={c.id}>
              <Button variant="ghost" onClick={() => onPick(c)}>{line(c)}</Button>
            </ListItem>
          ))}
        </List>
      )}
    </Stack>
  );
}

type Method = "cash" | "bank" | "usd" | "credit";

/**
 * «الدفع» (H4, H6, M1): the methods at the top (نقداً | بنكك | دولار | آجل), the received amount, and a live preview from the same rules
 * the sale is posted with (payment.ts: previewPayment = buildPayments + settlePayments, at the rate and rounding step of `ctx`, which the
 * till reads from the cart as checkout does). Bankak fills what is still owed and asks for its operation number (required); dollars
 * show the rate and the total in dollars; «آجل» puts the rest on the customer, picked here when the sale has none. Nothing typed =
 * the exact total in cash (F12, Enter). autoFocus=false after a touch: the amount field is not focused (no soft keyboard pops up).
 */
export function PayDialog({ open, ctx, customer, db, focusAmount, onPickCustomer, onClose, onPay, errorText, codeError }: {
  open: boolean;
  /** null while it is read (a moment) */
  ctx: PayContext | null;
  /** the sale's customer (not the cash customer) */
  customer: LocalCustomer | null;
  db: PosDb;
  /** the received amount takes the focus (false after a touch: no soft keyboard) */
  focusAmount: boolean;
  onPickCustomer: (c: LocalCustomer) => Promise<void>;
  onClose: () => void;
  onPay: (p: PosPayment[]) => Promise<void>;
  errorText: ErrorText;
  /** a local refusal code as the till words it */
  codeError: (code: string) => string;
}) {
  const t = useTranslations("pos");
  const line = useCustomerLine();
  const [form, setForm] = useState<PayForm>(EMPTY_FORM);
  const [shown, setShown] = useState<{ bank: boolean; usd: boolean }>({ bank: false, usd: false });
  const [picking, setPicking] = useState(false);
  /** the till reads the cart again after a customer was picked here (its prices may change): nothing is sent meanwhile (review M-a) */
  const [refreshing, setRefreshing] = useState(false);
  const [refError, setRefError] = useState<string | null>(null);
  const s = useSubmit(errorText);
  const cashRef = useRef<HTMLInputElement>(null);
  const refRef = useRef<HTMLInputElement>(null);
  const usdRef = useRef<HTMLInputElement>(null);
  const set = (k: keyof PayForm, v: string | boolean) => { setForm((f) => ({ ...f, [k]: v })); s.setError(null); if (k === "ref" || k === "bank") setRefError(null); };
  const focusSoon = (el: { current: HTMLInputElement | null }) => setTimeout(() => el.current?.focus(), 0);
  const preview = ctx ? previewPayment(form, ctx) : null;

  function choose(m: Method) {
    if (m === "cash") return cashRef.current?.focus();
    if (m === "bank") {
      setShown((x) => ({ ...x, bank: true }));
      if (ctx) set("bank", bankFill(form, ctx));
      return focusSoon(refRef);
    }
    if (m === "usd") {
      setShown((x) => ({ ...x, usd: true }));
      return focusSoon(usdRef);
    }
    // «آجل»: on the sale's customer; none yet: picked here
    if (!customer) return setPicking(true);
    set("credit", !form.credit);
  }

  function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (refreshing) return;
    // the cart could not be totalled (a discount above its amount): said, never a silent no-op
    if (!ctx || !preview) return s.setError(codeError("DISCOUNT_EXCEEDS"));
    if (preview.code === "BANK_REF_REQUIRED") {
      setRefError(t("errors.BANK_REF_REQUIRED"));
      return refRef.current?.focus();
    }
    if (preview.code || !preview.payments) return s.setError(codeError(preview.code ?? "INVALID_AMOUNT"));
    const payments = preview.payments;
    void s.run(() => onPay(payments));
  }

  const pressed0 = { bank: shown.bank || !!form.bank, usd: shown.usd || !!form.usd, credit: form.credit };
  // «نقداً» is a method like the others (review M-h): in use when cash is typed, or when nothing else is (the exact total in cash)
  const pressed = { ...pressed0, cash: !!form.cash || (!pressed0.bank && !pressed0.usd && !pressed0.credit) };
  const title = ctx ? t("pay.title", { total: money(ctx.total), currency: t("currency") }) : t("pay.titlePlain");
  return (
    <FormDialog open={open} title={title} onClose={onClose} onSubmit={submit} pending={s.pending} error={s.error}
      submitLabel={t("pay.submit")} cancelLabel={t("cancel")} wide headerClose={false} submitDisabled={refreshing}>
      <PosChoices label={t("pay.methods")} onChoose={(m) => choose(m as Method)} disabled={refreshing}
        options={(["cash", "bank", "usd", "credit"] as const).map((m) => ({ id: m, label: t(`pay.method.${m}`), pressed: pressed[m] }))} />
      <TextInput ref={cashRef} label={t("pay.cash")} inputMode="decimal" dir="ltr" value={form.cash} onChange={(e) => set("cash", e.target.value)}
        hint={t("pay.cashHint")} {...(focusAmount ? { "data-autofocus": "" } : {})} />
      {pressed.bank ? (
        <Row>
          <TextInput label={t("pay.bank")} inputMode="decimal" dir="ltr" value={form.bank} onChange={(e) => set("bank", e.target.value)} />
          <TextInput ref={refRef} label={t("pay.bankRef")} dir="ltr" value={form.ref} onChange={(e) => set("ref", e.target.value)}
            autoComplete="off" required={!!form.bank} error={refError ?? undefined} />
        </Row>
      ) : null}
      {pressed.usd ? (
        <TextInput ref={usdRef} label={t("pay.usd")} inputMode="decimal" dir="ltr" value={form.usd} onChange={(e) => set("usd", e.target.value)}
          hint={preview?.rate ? t("pay.usdRate", { rate: money(preview.rate), usd: preview.totalUsd ?? "" }) : t("errors.RATE_MISSING")} />
      ) : null}
      {form.credit && customer ? <Text>{t("pay.creditOn", { customer: line(customer) })}</Text> : null}
      {picking && !customer ? (
        <Stack>
          <Text>{t("pay.creditPick")}</Text>
          <CustomerSearch db={db} onPick={(c) => {
            if (!c) return;
            setRefreshing(true);
            void onPickCustomer(c).then(() => { setPicking(false); set("credit", true); }).finally(() => setRefreshing(false));
          }} />
        </Stack>
      ) : null}
      {preview ? <PayPreview preview={preview} /> : null}
    </FormDialog>
  );
}

/** The figure the cashier acts on, read politely as it changes: the change to give back, what is still owed, the rest in cash, the credit. */
function PayPreview({ preview }: { preview: ReturnType<typeof previewPayment> }) {
  const t = useTranslations("pos");
  let label: string | null = null;
  let value: string | null = null;
  let due = false;
  if (preview.ok && Number(preview.change) > 0) { label = t("pay.change"); value = money(preview.change); }
  else if (!preview.ok && Number(preview.owed) > 0) { label = t("pay.owed"); value = money(preview.owed); due = true; }
  else if (preview.ok && preview.autoCash) { label = t("pay.restCash"); value = money(preview.autoCash); }
  else if (preview.ok && preview.credit) { label = t("pay.creditAmount"); value = money(preview.credit); }
  // covered, but not as the sale takes it: change only comes out of cash (not Bankak, not a sale partly on credit)
  else if (!preview.ok && preview.code === "PAYMENT_SUM") { label = t("pay.overNonCash"); due = true; }
  return <PosPayFigure label={label} value={value ? `${value} ${t("currency")}` : null} due={due} testId="pos-pay-preview" />;
}

/**
 * The discount (M2): on the whole invoice (F4, the button) or on one line (that line's own «خصم»), as a percentage only (owner decision 4).
 * Under the field, the cashier's own limit; above it a supervisor's POS PIN (the approval dialog), and when no supervisor on this device has
 * a PIN the dialog says so with the fix, instead of an approval nobody can give.
 */
export function DiscountDialog({ open, lineName, limit, onClose, onApply }: {
  open: boolean;
  /** the line's name in the screen's language; null = the whole invoice */
  lineName: string | null;
  /** the branch limit and whether the cashier may go above it alone; null while it is read */
  limit: { pct: string; free: boolean } | null;
  onClose: () => void;
  onApply: (pct: string) => Promise<string | null>;
}) {
  const t = useTranslations("pos");
  const [pct, setPct] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [pending, setPending] = useState(false);
  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const v = amount(pct);
    if (!v) return setError(t("discountErrors.INVALID"));
    setPending(true);
    try {
      setError(await onApply(v));
    } finally {
      setPending(false);
    }
  }
  return (
    <FormDialog open={open} title={lineName ? t("discount.titleLine", { name: lineName }) : t("discount.titleInvoice")} onClose={onClose}
      onSubmit={submit} pending={pending} error={error} submitLabel={t("discount.submit")} cancelLabel={t("cancel")} headerClose={false}>
      <TextInput label={t("discount.pct")} inputMode="decimal" dir="ltr" value={pct} onChange={(e) => { setPct(e.target.value); setError(null); }}
        data-autofocus="" hint={limit && !limit.free ? t("discount.limit", { pct: limit.pct }) : undefined} />
    </FormDialog>
  );
}

/**
 * A supervisor's POS PIN for a discount above the branch limit or a credit over the customer's limit: checked offline against the
 * cached POS PIN hash (pin.ts). Members who hold the right but set no POS PIN are named, with where to set it.
 */
export function ApproveDiscount({ open, kind = "discount", about, approvers, withoutPin = [], db, onClose, onApproved }: {
  /** about: what is approved besides (T009: the lines below their lowest price, each with it) */
  open: boolean; kind?: "discount" | "credit" | "minPrice"; about?: string | null; approvers: LocalUser[]; withoutPin?: LocalUser[]; db: PosDb; onClose: () => void;
  onApproved: (approverMemberId: string) => Promise<string | null>;
}) {
  const t = useTranslations("pos");
  const guard = useMemo(() => createPinGuard({ db }), [db]);
  const label = useMemberLabel();
  const [who, setWho] = useState(() => approvers[0]?.member_id ?? "");
  const [error, setError] = useState<string | null>(null);
  const [pending, setPending] = useState(false);
  async function approve(pin: string) {
    setPending(true);
    try {
      if (await guard.lockedUntil(who)) return setError(t("lock.locked", { minutes: 5 }));
      if (!(await guard.verify(who, pin))) return setError(t("lock.wrong"));
      setError(await onApproved(who));
    } finally {
      setPending(false);
    }
  }
  const why = kind === "credit" ? t("approval.creditDescription") : kind === "minPrice" ? t("approval.minDescription") : t("approval.description");
  return (
    <ApprovalDialog open={open} title={kind === "credit" ? t("approval.creditTitle") : kind === "minPrice" ? t("approval.minTitle") : t("approval.title")}
      description={[about, why, withoutPin.length > 0 ? t("approval.noPin", { names: withoutPin.map((u) => label(u)).join(t("review.separator")) }) : null].filter(Boolean).join(" ")}
      pinLabel={t("lock.pin")}
      requiredMessage={t("lock.required")} submitLabel={t("approval.submit")} cancelLabel={t("cancel")} onApprove={approve} onClose={onClose}
      pending={pending} error={error}
      approver={{ label: t("approval.approver"), value: who, onChange: setWho, emptyMessage: t("approval.none"),
        options: approvers.map((u) => ({ value: u.member_id, label: label(u) })) }} />
  );
}

/** The sale's customer (F2): the search takes the focus; «عميل نقدي» goes back to the cash customer. Escape or «إلغاء» closes it. */
export function CustomerDialog({ open, db, onClose, onPick }: { open: boolean; db: PosDb; onClose: () => void; onPick: (c: LocalCustomer | null) => void }) {
  const t = useTranslations("pos");
  return (
    <Dialog open={open} onClose={onClose} title={t("customer.title")} closeLabel={t("cancel")}>
      {open ? <CustomerSearch db={db} onPick={onPick} focusFirst cash /> : null}
    </Dialog>
  );
}

/**
 * Cash in or out of the drawer (M4), always against a counter account of the bootstrap's list (an expense, another cash box: E2-I3).
 * Opened in its mode («إيداع» or «سحب»); the accounts are big buttons by name (no codes on the till), the only one chosen at once.
 * What is posted is unchanged.
 */
export function CashDialog({ open, kind, counters, onClose, onSave, errorText, onRefresh }: {
  open: boolean; kind: "in" | "out"; counters: CashCounter[]; onClose: () => void;
  /** the device asks the server again (C8, nav N3): the accountant set the counter accounts meanwhile */
  onRefresh?: () => void;
  onSave: (kind: "in" | "out", amount: string, counterAccountId: string, reason?: string) => Promise<void>; errorText: ErrorText;
}) {
  const t = useTranslations("pos");
  const [value, setValue] = useState("");
  const [picked, setPicked] = useState("");
  const counter = counters.length === 1 ? counters[0].account_id : picked;
  const [reason, setReason] = useState("");
  const s = useSubmit(errorText);
  const en = typeof document !== "undefined" && document.documentElement.lang === "en";
  function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const v = amount(value);
    if (!v) return s.setError(t("errors.INVALID_AMOUNT"));
    if (!counter) return s.setError(t("errors.COUNTER_REQUIRED"));
    void s.run(() => onSave(kind, v, counter, reason.trim() || undefined));
  }
  return (
    <FormDialog open={open} title={kind === "in" ? t("cash.titleIn") : t("cash.titleOut")} onClose={onClose} onSubmit={submit} pending={s.pending}
      error={s.error} submitLabel={kind === "in" ? t("cash.submitIn") : t("cash.submitOut")} cancelLabel={t("cancel")}
      submitDisabled={counters.length === 0} headerClose={false}>
      {counters.length === 0 ? <Alert tone="warning" action={onRefresh ? <Button type="button" variant="ghost" onClick={onRefresh}>{t("cash.refresh")}</Button> : undefined}>{t("cash.counterNone")}</Alert> : null}
      <TextInput label={t("cash.amount")} inputMode="decimal" dir="ltr" value={value} onChange={(e) => setValue(e.target.value)} data-autofocus="" />
      {counters.length > 0 ? (
        <PosChoices label={t("cash.counter")} onChoose={(id) => { setPicked(id); s.setError(null); }}
          options={counters.map((c) => ({ id: c.account_id, label: en && c.name_en ? c.name_en : c.name_ar, pressed: counter === c.account_id }))} />
      ) : null}
      <TextInput label={t("cash.reason")} value={reason} onChange={(e) => setReason(e.target.value)} maxLength={200} />
    </FormDialog>
  );
}


export function CloseShiftDialog({ open, onClose, onCloseShift, errorText }: {
  open: boolean; onClose: () => void; onCloseShift: (counted: string) => Promise<void>; errorText: ErrorText;
}) {
  const t = useTranslations("pos");
  const [counted, setCounted] = useState("");
  const s = useSubmit(errorText);
  function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const v = amount(counted);
    if (v === null || v === "") return s.setError(t("errors.INVALID_AMOUNT"));
    void s.run(async () => { await onCloseShift(v); setCounted(""); });
  }
  return (
    <FormDialog open={open} title={t("shift.closeTitle")} onClose={onClose} onSubmit={submit} pending={s.pending} error={s.error}
      submitLabel={t("shift.close")} cancelLabel={t("cancel")} headerClose={false}>
      <Text>{t("shift.closeHint")}</Text>
      <TextInput label={t("shift.counted")} inputMode="decimal" dir="ltr" value={counted} onChange={(e) => setCounted(e.target.value)} data-autofocus="" />
    </FormDialog>
  );
}

/** The Z report after a close: on screen, printable on the receipt printer. */
export function ZDialog({ report, logo, onClose }: {
  report: ZReport | null;
  /** the device's logo (logo-cache.ts cachedLogo), printed at the top as on the receipt; null = none */
  logo?: () => Promise<string | null>;
  onClose: () => void;
}) {
  const t = useTranslations("pos");
  if (!report) return null;
  const items = [
    { term: t("z.invoices"), value: String(report.invoices) },
    { term: t("z.total"), value: money(report.total) },
    { term: t("methods.cash"), value: money(report.byMethod.cash) },
    { term: t("methods.bank"), value: money(report.byMethod.bank) },
    { term: t("methods.credit"), value: money(report.byMethod.credit) },
    { term: t("methods.cash_usd"), value: `${money(report.byMethod.cash_usd)} (${money(report.usdReceived)} USD)` },
    { term: t("z.opening"), value: money(report.opening) },
    { term: t("z.cashIn"), value: money(report.cashIn) },
    { term: t("z.cashOut"), value: money(report.cashOut) },
    { term: t("z.expected"), value: money(report.expectedCash) },
    { term: t("z.counted"), value: report.counted ? money(report.counted) : "—" },
    { term: t("z.difference"), value: report.difference ? money(report.difference) : "—" },
  ];
  return (
    <Dialog open onClose={onClose} title={t("z.title")} closeLabel={t("z.done")}>
      <Stack>
        <DescriptionList items={items} />
        <Row>
          <Button variant="primary" onClick={() => void (async () => {
            const rows = items.map((i) => ({ term: String(i.term), value: String(i.value) }));
            const image = logo ? await logo().catch(() => null) : null;
            await printHtml(zHtml(t("z.title"), rows, document.documentElement.lang === "en" ? "en" : "ar", image));
          })()}>{t("z.print")}</Button>
          <Button onClick={onClose}>{t("z.done")}</Button>
        </Row>
      </Stack>
    </Dialog>
  );
}

/**
 * The documents to follow up on this device: those the server refused (with the reason, never a raw code) and those posted for the
 * manager's review. Nothing here is resent by the till: the back office retries or discards them, and the delta brings the outcome.
 */
export function SyncIssuesDialog({ open, db, onClose }: { open: boolean; db: PosDb; onClose: () => void }) {
  const t = useTranslations("pos");
  const [rows, setRows] = useState<OutboxRow[]>([]);
  useEffect(() => {
    if (!open) return;
    void db.outbox.filter((r) => r.status === "rejected" || !!r.superseded || (r.status === "synced" && ((r.reviewCodes?.length ?? 0) > 0 || !!r.reviewOutcome))).toArray().then(setRows);
  }, [open, db]);
  const rejected = rows.filter((r) => r.status === "rejected");
  const review = rows.filter((r) => r.status === "synced" && (r.reviewCodes?.length ?? 0) > 0);
  // reviews the manager closed (fix wave 6 round 1): accepted, or closed when their shift arrived
  const reviewed = rows.filter((r) => r.status === "synced" && (r.reviewCodes?.length ?? 0) === 0 && !!r.reviewOutcome);
  // a refused close the cashier's own close of that shift replaced (N6 rule F): not posted, nothing left to do
  const superseded = rows.filter((r) => r.superseded);
  const title = (r: OutboxRow) => {
    const n = r.kind === "invoice" ? ` ${(r.doc as PosInvoice).number}` : "";
    return `${t(`sync.kinds.${r.kind}`)}${n}`;
  };
  const why = (codes: string[], posted: boolean) => codes.map((c) => t(`sync.codes.${syncCodeKey(c, posted)}`)).join(" ");
  return (
    <Dialog open={open} onClose={onClose} title={t("sync.title")} closeLabel={t("z.done")}>
      <Stack>
        {rows.length === 0 ? <Text variant="meta">{t("sync.none")}</Text> : null}
        {rejected.length > 0 ? (
          <>
            <Text>{t("sync.rejected")}</Text>
            <List>{rejected.map((r) => <ListItem key={r.key}>{`${title(r)}: ${why([r.lastError ?? ""], false)}`}</ListItem>)}</List>
          </>
        ) : null}
        {review.length > 0 ? (
          <>
            <Text>{t("sync.review")}</Text>
            <List>{review.map((r) => <ListItem key={r.key}>{`${title(r)}: ${why(r.reviewCodes ?? [], true)}`}</ListItem>)}</List>
          </>
        ) : null}
        {reviewed.length > 0 ? (
          <>
            <Text>{t("sync.reviewed")}</Text>
            <List>{reviewed.map((r) => <ListItem key={r.key}>{`${title(r)}: ${t(`sync.outcome.${r.reviewOutcome}`)}`}</ListItem>)}</List>
          </>
        ) : null}
        {superseded.length > 0 ? (
          <List>{superseded.map((r) => <ListItem key={r.key}>{`${title(r)}: ${t("sync.outcome.superseded")}`}</ListItem>)}</List>
        ) : null}
        {rows.length > 0 ? <Text variant="meta">{t("sync.handled")}</Text> : null}
      </Stack>
    </Dialog>
  );
}

/**
 * Another unit of an item (a carton instead of a piece): each unit with the price a line would get, one button each (feat/pos-manual-entry).
 * Reached from a card's unit button (touch, mouse, or Tab from the card); Escape closes it.
 */
export function UnitsDialog({ open, name, units, onPick, onClose }: {
  open: boolean;
  name: string;
  units: { id: string; label: string; price: string | null; base: boolean }[];
  onPick: (itemUnitId: string) => void;
  onClose: () => void;
}) {
  const t = useTranslations("pos");
  return (
    <Dialog open={open} onClose={onClose} title={t("units.title", { name })} closeLabel={t("cancel")}>
      <List>
        {units.map((u) => (
          <ListItem key={u.id}>
            <Button block onClick={() => onPick(u.id)}>
              {`${u.label}${u.base ? ` (${t("units.base")})` : ""} — ${u.price ?? t("units.noPrice")}`}
            </Button>
          </ListItem>
        ))}
      </List>
    </Dialog>
  );
}
