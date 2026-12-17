"use client";

import { useTranslations } from "next-intl";
import { useEffect, useMemo, useState } from "react";
import type { FormEvent } from "react";
import { ApprovalDialog } from "@/components/ui/ApprovalDialog";
import { Button } from "@/components/ui/Button";
import { Dialog } from "@/components/ui/Dialog";
import { FormDialog } from "@/components/ui/dialogs";
import { Alert } from "@/components/ui/Alert";
import { Checkbox, RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { Row, Stack } from "@/components/ui/layout";
import { DescriptionList, List, ListItem } from "@/components/ui/List";
import { Text } from "@/components/ui/text";
import { parseAmountInput } from "@/lib/money/parse";
import type { CartLine } from "@/pos/client-service";
import type { PosDb } from "@/pos/local-repository";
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
function amount(raw: string): string | null | "" {
  if (raw.trim() === "") return "";
  const v = parseAmountInput(raw);
  return v === null || v.startsWith("-") ? null : v;
}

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
 * onHandOver (N4b round 2): a cashier who closed the shift from the drawer panel is not forced to open another one: the dialog's second
 * button is «سلّم الوردية / خروج», which opens the hand-over (upload, sign out).
 */
export function OpenShiftDialog({ open, onOpen, errorText, onHandOver }: { open: boolean; onOpen: (cash: string) => Promise<void>; errorText: ErrorText; onHandOver?: () => void }) {
  const t = useTranslations("pos");
  const [cash, setCash] = useState("");
  const s = useSubmit(errorText);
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
      submitLabel={t("shift.open")} cancelLabel={onHandOver ? t("handOver.action") : t("cancel")}>
      <TextInput label={t("shift.opening")} inputMode="decimal" dir="ltr" value={cash} onChange={(e) => setCash(e.target.value)} />
    </FormDialog>
  );
}

export function PayDialog({ open, total, hasCustomer, onClose, onPay, errorText }: {
  open: boolean; total: string; hasCustomer: boolean; onClose: () => void; onPay: (p: PosPayment[]) => Promise<void>; errorText: ErrorText;
}) {
  const t = useTranslations("pos");
  const [cash, setCash] = useState("");
  const [bank, setBank] = useState("");
  const [ref, setRef] = useState("");
  const [usd, setUsd] = useState("");
  const [credit, setCredit] = useState(false);
  const s = useSubmit(errorText);

  const parts = { cash: amount(cash), bank: amount(bank), usd: amount(usd) };
  const sdg = [parts.cash, parts.bank].reduce((a, v) => a + (v ? Number(v) : 0), 0);
  const back = Math.round((sdg - Number(total)) * 100) / 100;

  function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (parts.cash === null || parts.bank === null || parts.usd === null) return s.setError(t("errors.INVALID_AMOUNT"));
    const payments: PosPayment[] = [];
    if (parts.cash) payments.push({ method: "cash", amount: parts.cash, currency: "SDG" });
    if (parts.bank) payments.push({ method: "bank", amount: parts.bank, currency: "SDG", ...(ref.trim() ? { reference: ref.trim() } : {}) });
    if (parts.usd) payments.push({ method: "cash_usd", amount: parts.usd, currency: "USD" });
    const paid = Math.round(sdg * 100) / 100;
    if (credit) {
      const rest = Math.round((Number(total) - paid) * 100) / 100;
      if (rest > 0) payments.push({ method: "credit", amount: rest.toFixed(2), currency: "SDG" });
    }
    // nothing typed: the exact total in cash (the quickest sale)
    if (payments.length === 0) payments.push({ method: "cash", amount: Number(total).toFixed(2), currency: "SDG" });
    void s.run(() => onPay(payments));
  }

  return (
    <FormDialog open={open} title={t("pay.title", { total: money(total) })} onClose={onClose} onSubmit={submit} pending={s.pending} error={s.error}
      submitLabel={t("pay.submit")} cancelLabel={t("cancel")} wide>
      <TextInput label={t("pay.cash")} inputMode="decimal" dir="ltr" value={cash} onChange={(e) => setCash(e.target.value)}
        hint={t("pay.cashHint")} />
      <Row>
        <TextInput label={t("pay.bank")} inputMode="decimal" dir="ltr" value={bank} onChange={(e) => setBank(e.target.value)} />
        <TextInput label={t("pay.bankRef")} dir="ltr" value={ref} onChange={(e) => setRef(e.target.value)} />
      </Row>
      <TextInput label={t("pay.usd")} inputMode="decimal" dir="ltr" value={usd} onChange={(e) => setUsd(e.target.value)} hint={t("pay.usdHint")} />
      {hasCustomer ? <Checkbox label={t("pay.credit")} checked={credit} onChange={(e) => setCredit(e.target.checked)} /> : null}
      {back > 0 && !parts.usd ? <Text variant="num">{t("pay.changePreview", { change: money(back.toFixed(2)) })}</Text> : null}
    </FormDialog>
  );
}

export function DiscountDialog({ open, line, onClose, onApply }: {
  open: boolean; line: CartLine | null; onClose: () => void; onApply: (lineId: string | null, pct: string) => Promise<string | null>;
}) {
  const t = useTranslations("pos");
  const [pct, setPct] = useState("");
  const [target, setTarget] = useState<"invoice" | "line">("invoice");
  const [error, setError] = useState<string | null>(null);
  const [pending, setPending] = useState(false);
  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const v = amount(pct);
    if (!v) return setError(t("discountErrors.INVALID"));
    setPending(true);
    try {
      setError(await onApply(target === "line" && line ? line.id : null, v));
    } finally {
      setPending(false);
    }
  }
  return (
    <FormDialog open={open} title={t("discount.title")} onClose={onClose} onSubmit={submit} pending={pending} error={error}
      submitLabel={t("discount.submit")} cancelLabel={t("cancel")}>
      {line ? (
        <RadioGroup legend={t("discount.target")} name="pos-discount-target" value={target} onChange={(v) => setTarget(v as "invoice" | "line")}
          options={[{ value: "invoice", label: t("discount.invoice") }, { value: "line", label: t("discount.line", { name: line.name_ar }) }]} />
      ) : null}
      <TextInput label={t("discount.pct")} inputMode="decimal" dir="ltr" value={pct} onChange={(e) => setPct(e.target.value)} />
    </FormDialog>
  );
}

/**
 * A supervisor's POS PIN for a discount above the branch limit or a credit over the customer's limit: checked offline against the
 * cached POS PIN hash (pin.ts). Members who hold the right but set no POS PIN are named, with where to set it.
 */
export function ApproveDiscount({ open, kind = "discount", approvers, withoutPin = [], db, onClose, onApproved }: {
  open: boolean; kind?: "discount" | "credit"; approvers: LocalUser[]; withoutPin?: LocalUser[]; db: PosDb; onClose: () => void;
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
  return (
    <ApprovalDialog open={open} title={kind === "credit" ? t("approval.creditTitle") : t("approval.title")}
      description={withoutPin.length > 0
        ? `${kind === "credit" ? t("approval.creditDescription") : t("approval.description")} ${t("approval.noPin", { names: withoutPin.map((u) => label(u)).join(t("review.separator")) })}`
        : kind === "credit" ? t("approval.creditDescription") : t("approval.description")}
      pinLabel={t("lock.pin")}
      requiredMessage={t("lock.required")} submitLabel={t("approval.submit")} cancelLabel={t("cancel")} onApprove={approve} onClose={onClose}
      pending={pending} error={error}
      approver={{ label: t("approval.approver"), value: who, onChange: setWho, emptyMessage: t("approval.none"),
        options: approvers.map((u) => ({ value: u.member_id, label: label(u) })) }} />
  );
}

export function CustomerDialog({ open, db, onClose, onPick }: { open: boolean; db: PosDb; onClose: () => void; onPick: (c: LocalCustomer | null) => void }) {
  const t = useTranslations("pos");
  const [q, setQ] = useState("");
  const [rows, setRows] = useState<LocalCustomer[]>([]);
  useEffect(() => {
    if (!open) return;
    const term = q.trim();
    void db.customers.filter((c) => c.is_active && !c.is_cash_customer && (!term || c.name.includes(term) || (c.phone ?? "").includes(term) || (c.code ?? "") === term))
      .limit(20).toArray().then(setRows);
  }, [open, q, db]);
  return (
    <Dialog open={open} onClose={onClose} title={t("customer.title")} closeLabel={t("cancel")}>
      <Stack>
        <TextInput label={t("customer.search")} value={q} onChange={(e) => setQ(e.target.value)} />
        <Button onClick={() => onPick(null)}>{t("cashCustomer")}</Button>
        {rows.length === 0 ? <Text variant="meta">{t("customer.none")}</Text> : (
          <List variant="results">
            {rows.map((c) => (
              <ListItem key={c.id}>
                <Button variant="ghost" onClick={() => onPick(c)}>
                  {c.credit_limit === null ? `${c.name}` : t("customer.row", { name: c.name, balance: money(c.balance), limit: money(c.credit_limit) })}
                </Button>
              </ListItem>
            ))}
          </List>
        )}
      </Stack>
    </Dialog>
  );
}

/** Cash in or out of the drawer, always against a counter account of the bootstrap's list (an expense, another cash box: E2-I3). */
export function CashDialog({ open, counters, onClose, onSave, errorText, onRefresh }: {
  open: boolean; counters: CashCounter[]; onClose: () => void;
  /** the device asks the server again (C8, nav N3): the accountant set the counter accounts meanwhile */
  onRefresh?: () => void;
  onSave: (kind: "in" | "out", amount: string, counterAccountId: string, reason?: string) => Promise<void>; errorText: ErrorText;
}) {
  const t = useTranslations("pos");
  const [kind, setKind] = useState<"in" | "out">("out");
  const [value, setValue] = useState("");
  const [counter, setCounter] = useState("");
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
    <FormDialog open={open} title={t("cash.title")} onClose={onClose} onSubmit={submit} pending={s.pending} error={s.error}
      submitLabel={t("cash.submit")} cancelLabel={t("cancel")} submitDisabled={counters.length === 0}>
      {counters.length === 0 ? <Alert tone="warning" action={onRefresh ? <Button type="button" variant="ghost" onClick={onRefresh}>{t("cash.refresh")}</Button> : undefined}>{t("cash.counterNone")}</Alert> : null}
      <RadioGroup legend={t("cash.kind")} name="pos-cash-kind" value={kind} onChange={(v) => setKind(v as "in" | "out")}
        options={[{ value: "out", label: t("cash.out") }, { value: "in", label: t("cash.in") }]} />
      <Select label={t("cash.counter")} value={counter} onChange={(e) => setCounter(e.target.value)}
        options={[{ value: "", label: t("cash.counterPick") }, ...counters.map((c) => ({
          value: c.account_id, label: `${c.code} — ${en && c.name_en ? c.name_en : c.name_ar} (${t(`cash.kinds.${c.kind}`)})`,
        }))]} />
      <TextInput label={t("cash.amount")} inputMode="decimal" dir="ltr" value={value} onChange={(e) => setValue(e.target.value)} />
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
      submitLabel={t("shift.close")} cancelLabel={t("cancel")}>
      <Text>{t("shift.closeHint")}</Text>
      <TextInput label={t("shift.counted")} inputMode="decimal" dir="ltr" value={counted} onChange={(e) => setCounted(e.target.value)} />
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
