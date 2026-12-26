"use client";

import { draftOf, nextVersion } from "@/lib/actions/recorded-read";
import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { ontoId, useNegativeCash } from "@/components/NegativeCash";
import { useMemo, useRef, useState } from "react";
import type { FormEvent, ReactNode } from "react";
import { Amount } from "@/components/ui/Amount";
import { FixLink } from "@/components/ui/FixLink";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Dialog } from "@/components/ui/Dialog";
import { Field } from "@/components/ui/Field";
import { Link } from "@/components/ui/Link";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { StatusBadge } from "@/components/ui/StatusBadge";
import type { DocumentPlace } from "@/lib/branch/document-default";
import type { BranchScope } from "@/lib/branch/list-scope";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { usePlace } from "@/lib/hooks/usePlace";
import { useSettledChoice } from "@/lib/hooks/useSettledChoice";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { AccountRow, CashAccountRow, VoucherRow, VoucherType } from "@/types/accounting";
import { cancelVoucherAction, postVoucherAction } from "../actions";
import { accountOptions } from "./account-options";
import { fmt, fmtDate, today } from "./format";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { andThen } from "@/lib/text/and-then";
import { byName, useNotify } from "@/lib/hooks/useNotify";
import { Alert, ErrorAlert, WarningAlert } from "@/components/ui/Alert";
import { Form } from "@/components/ui/Form";

const TONE = { draft: "draft", posted: "posted", cancelled: "cancelled" } as const;

/**
 * Vouchers (accountant): list with cancel, and a form for receipt / payment / transfer. Allocations to party documents
 * are not offered yet (no settleable document type exists before T004 / T005).
 */
export function VouchersManager({ companyId, vouchers, boxes, place, accounts, canPost, initialOpen, scope = null, empty }: {
  companyId: string;
  vouchers: VoucherRow[];
  boxes: CashAccountRow[];
  /** the document's branch (R42) and the branches' names: the form starts on that branch's own, or on none and says so */
  place: DocumentPlace;
  accounts: AccountRow[];
  canPost: boolean;
  /** the list is narrowed to the shell's branch (R42): what was saved in another says where it is; `empty` = its empty state */
  scope?: BranchScope | null;
  empty?: ReactNode;
  /** Design preview only. */
  initialOpen?: boolean;
}) {
  const t = useTranslations("accounting.vouchers");
  const a = useTranslations("accounting");
  const te = useTranslations("errors");
  const tb = useTranslations("branchScope");
  const notify = useNotify();
  const locale = useLocale();
  const [open, setOpen] = useState(!!initialOpen);
  /** counts the vouchers started over in the dialog (its key) */
  const [dialog, setDialog] = useState(0);
  const [cancelling, setCancelling] = useState<VoucherRow | null>(null);
  /** the last one saved is in another branch than the list below shows: why it is not there (R42), as long as that is so */
  const [away, setAway] = useState<{ text: string; branch: string } | null>(null);
  const [left, setLeft] = useState<string | null>(null);
  const boxById = useMemo(() => new Map(boxes.map((b) => [b.id, b])), [boxes]);
  const accById = useMemo(() => new Map(accounts.map((x) => [x.id, x])), [accounts]);

  const counterpart = (v: VoucherRow) => {
    if (v.toCashAccountId) return boxById.get(v.toCashAccountId)?.name ?? "—";
    const acc = v.counterAccountId ? accById.get(v.counterAccountId) : undefined;
    return acc ? `${acc.code} ${locale === "en" && acc.nameEn ? acc.nameEn : acc.nameAr}` : "—";
  };

  return (
    <div className="mz-stack mz-stack--lg">
      {left ? <WarningAlert action={<Button variant="ghost" href={`${scope && !vouchers.some((v) => v.id === left) ? scope.allHref : ""}#voucher-${left}`}>{te("recorded.openDraft")}</Button>}>{te("recorded.leftDraft")}</WarningAlert> : null}
      {away && scope && away.branch !== scope.branchId ? <Alert tone="info"><span data-testid="saved-elsewhere">{andThen(away.text, tb("elsewhere", { branch: place.names[away.branch] ?? "—" }))}</span></Alert> : null}
      {canPost ? (
        <div className="mz-row">
          <Button variant="primary" onClick={() => { setLeft(null); setOpen(true); }} disabled={boxes.length === 0}>{t("new")}</Button>
          {boxes.length === 0 ? <><span className="mz-meta">{t("noBoxes")}</span><FixLink fix={{ id: "cash" }} /></> : null}
        </div>
      ) : null}
      <Card>
        {vouchers.length === 0 ? (
          empty ?? <p className="mz-body">{t("empty")}</p>
        ) : (
          <div className="mz-table-wrap">
            <table className="mz-table">
              <thead>
                <tr>
                  <th scope="col">{t("number")}</th>
                  <th scope="col">{t("date")}</th>
                  <th scope="col">{t("type")}</th>
                  <th scope="col" className="mz-hide-sm">{t("box")}</th>
                  <th scope="col" className="mz-hide-sm">{t("counter")}</th>
                  <th scope="col">{t("counterparty")}</th>
                  <th scope="col" className="mz-num">{t("amount")}</th>
                  <th scope="col">{t("status")}</th>
                  <th scope="col"><span className="mz-sr">{t("cancel")}</span></th>
                </tr>
              </thead>
              <tbody>
                {vouchers.map((v) => (
                  <tr key={v.id} id={`voucher-${v.id}`}>
                    <td>{v.number && !v.hasParty ? <Link href={hrefWithBranch(`/${companyId}/accounting/vouchers/${v.id}`, scope?.branchId ?? null)}><bdi dir="ltr" className="mz-code">{v.number}</bdi></Link> : <span className="mz-code">{v.number ?? "—"}</span>}</td>
                    <td><bdi dir="ltr">{fmtDate(v.voucherDate)}</bdi></td>
                    <td>{t(`types.${v.type}`)}</td>
                    <td className="mz-hide-sm">{boxById.get(v.cashAccountId)?.name ?? "—"}</td>
                    <td className="mz-hide-sm">{counterpart(v)}</td>
                    <td>{v.counterpartyName ? <bdi>{v.counterpartyName}</bdi> : "—"}</td>
                    <td className="mz-num">
                      <Amount value={fmt(v.amount, "accountant", v.currency)} currency={v.currency}
                        tone={v.type === "receipt" ? "in" : v.type === "transfer" ? undefined : "out"} />
                    </td>
                    <td><StatusBadge tone={TONE[v.status]}>{a(`status.${v.status}`)}</StatusBadge></td>
                    <td>
                      {v.status !== "cancelled" ? (
                        <Button variant="ghost" onClick={() => { setCancelling(v); }}>
                          {t("cancel")}<span className="mz-sr"> {v.number ?? ""}</span>
                        </Button>
                      ) : null}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </Card>
      {canPost ? (
        <VoucherDialog key={`v-${dialog}`} onAnother={() => setDialog((n) => n + 1)} companyId={companyId} open={open} boxes={boxes} place={place} accounts={accounts} onClose={() => setOpen(false)}
          onPosted={(number, again, draft, branches) => {
            setOpen(false); setLeft(draft);
            // a transfer is in the paying box's branch and in the receiving one's
            setAway(scope && branches[0] && !branches.includes(scope.branchId) ? { text: t("posted", { number }), branch: branches[0] } : null);
            if (again) notify.warning(te("recorded.again", { number }), byName(number), { op: "again" }); else notify.success(t("posted", { number }));
          }} />
      ) : null}
      <CancelDialog key={`c-${cancelling?.id ?? ""}`} companyId={companyId} voucher={cancelling} onClose={() => setCancelling(null)}
        onDone={() => { setCancelling(null); setLeft(null); notify.success(t("cancelled"), { doc: cancelling?.number ? byName(cancelling.number) : undefined }); }} />
    </div>
  );
}

function VoucherDialog({ companyId, open, boxes, place, accounts, onClose, onPosted, onAnother }: {
  companyId: string; open: boolean; boxes: CashAccountRow[]; place: DocumentPlace; accounts: AccountRow[];
  onClose: () => void; /** `branches`: the paying box's, and a transfer's receiving one's */
  onPosted: (number: string, again: boolean, left: string | null, branches: string[]) => void;
  /** a new dialog: nothing of this voucher stays, its type is free again */
  onAnother: () => void;
}) {
  const t = useTranslations("accounting.vouchers");
  const c = useTranslations("common");
  const types = useTranslations("accounting.type");
  const ui = useUiMessages();
  const at = usePlace(place);
  const [boxMissing, setBoxMissing] = useState(false);
  const locale = useLocale();
  const router = useRouter();
  const cash = useNegativeCash();
  const form = useActionForm(cash.ask(postVoucherAction, ontoId));
  const [type, setType] = useState<Exclude<VoucherType, "expense">>("receipt");
  const boxOf = useSettledChoice(boxes.find((b) => b.isActive && b.branchId === place.branchId)?.id ?? "");
  const boxId = boxOf.value;
  const [draftId, setDraftId] = useState<string | undefined>();
  /** the version of that draft this form holds: a colleague's change after it is refused and said */
  const version = useRef<string | undefined>(undefined);
  const requestId = useDocumentRequestId();
  /** the draft of another type a lost press left, until a post tells of it */
  const left = useRef<string | null>(null);
  const active = boxes.filter((b) => b.isActive);
  const box = boxes.find((b) => b.id === boxId);
  // Counter accounts: posting accounts that are neither system accounts nor linked to a box (voucher_save_draft rule).
  const counters = accounts.filter((x) => !x.isGroup && x.isActive && x.systemKey === null && !x.isControl && !x.isCashBox);
  const destinations = active.filter((b) => b.id !== boxId && b.currency === box?.currency);
  const [toId, setToId] = useState("");
  const toBox = destinations.some((b) => b.id === toId) ? toId : "";

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    boxOf.settle();
    if (!boxId) return setBoxMissing(true);
    const d = new FormData(e.currentTarget);
    const voucherDate = String(d.get("date") ?? "") || undefined;
    const toCashAccountId = type === "transfer" ? toBox || undefined : undefined;
    const counterAccountId = type !== "transfer" ? String(d.get("counter") ?? "") || undefined : undefined;
    const amount = String(d.get("amount") ?? "");
    const send = (id: string | undefined) => form.submit({
      companyId,
      id,
      version: id ? version.current : undefined,
      // one id for the voucher on the screen, whatever is edited: a lost response must not create it twice
      requestId: requestId.get(),
      type,
      voucherDate,
      cashAccountId: boxId,
      toCashAccountId,
      counterAccountId,
      amount,
      counterpartyName: type === "transfer" ? undefined : String(d.get("counterparty") ?? "").trim() || undefined,
      reference: String(d.get("reference") ?? "").trim() || undefined,
      notes: String(d.get("notes") ?? "").trim() || undefined,
    });
    let res = await send(draftId);
    // the lost press left a draft of another type, which cannot change: this one is a voucher of its own, and the draft is said, never locked on
    const drafted = res && !res.ok ? (res.detail as { left?: string } | undefined)?.left : undefined;
    if (drafted) {
      left.current = drafted;
      requestId.reset();
      res = await send(undefined);
    }
    if (res?.ok) {
      setDraftId(undefined);
      boxOf.reset();
      requestId.reset();
      router.refresh();
      const done = res.data as { number?: string; replayed?: boolean };
      onPosted(String(done.number ?? ""), done.replayed === true, left.current, [boxId, ...(type === "transfer" ? [toBox] : [])].flatMap((id) => boxes.find((b) => b.id === id)?.branchId ?? []));
      left.current = null;
    } else if (res) {
      const id = draftOf(res);
      version.current = nextVersion(res, draftId, version.current);
      if (requestId.refused(res)) { setDraftId(id); router.refresh(); }
      else if (id) setDraftId(id);
    }
  }

  // a colleague recorded this very voucher: closed, it is done with, and the next one starts free
  const theirs = requestId.earlier !== null && (requestId.earlier.detail as { by?: string } | undefined)?.by === "same";
  return (
    <>
    <Dialog open={open} onClose={() => { boxOf.reset(); setBoxMissing(false); if (theirs) onAnother(); onClose(); }} title={t("new")} closeLabel={c("cancel")}>
      <Form onSubmit={onSubmit}>
        <RecordedBefore answer={requestId.earlier} onNew={onAnother} />
        <ErrorAlert error={form.error && !requestId.earlier ? form.error : null} refusal={form.refusal} />
        <fieldset className="mz-field" style={{ border: 0, padding: 0, margin: 0 }} disabled={!!draftId}>
          <legend className="mz-field__label">{t("type")}</legend>
          <div className="mz-seg">
            {(["receipt", "payment", "transfer"] as const).map((k) => (
              <label key={k}>
                <input type="radio" name="type" checked={type === k} onChange={() => setType(k)} />
                {t(`types.${k}`)}
              </label>
            ))}
          </div>
        </fieldset>
        <div className="mz-grid-2">
          <SearchSelect label={type === "transfer" ? t("fromBox") : t("box")} messages={ui.select} value={boxId} onChange={(v) => { setBoxMissing(false); boxOf.choose(v); }}
            onSame={boxOf.choose} placeholder={at.chooseBox} hint={at.boxHint(boxId, active)} required error={boxMissing && !boxId ? at.chooseBox : form.fields.cashAccountId}
            options={active.map((b) => ({ value: b.id, label: at.label(`${b.name}${b.currency !== "SDG" ? ` (${b.currency})` : ""}`, b.branchId) }))} />
          {type === "transfer" ? (
            // the destination stays when the new «from» box still allows it; otherwise it is emptied and must be chosen again
            <SearchSelect label={t("toBox")} name="to" required messages={ui.select} error={form.fields.toCashAccountId}
              value={toBox} onChange={setToId} placeholder={t("toBoxChoose")} options={destinations.map((b) => ({ value: b.id, label: at.label(b.name, b.branchId) }))} />
          ) : (
            <SearchSelect label={t("counter")} name="counter" required hint={t("counterHint")} error={form.fields.counterAccountId}
              messages={ui.select} placeholder={t("counterChoose")} limit={400} options={accountOptions(counters, { locale, typeName: (k) => types(k) })} />
          )}
          <Field label={`${t("amount")}${box ? ` (${box.currency})` : ""}`} name="amount" onChange={boxOf.settle} inputMode="decimal" dir="ltr" autoComplete="off"
            required error={form.fields.amount} />
          <Field label={t("date")} name="date" type="date" dir="ltr" defaultValue={today()} error={form.fields.voucherDate} />
          {type !== "transfer" ? (
            <Field label={`${t(type === "receipt" ? "payer" : "payee")} (${c("optional")})`} name="counterparty" maxLength={200} autoComplete="off" hint={t("counterpartyHint")} error={form.fields.counterpartyName} />
          ) : null}
          <Field label={`${t("reference")} (${c("optional")})`} name="reference" maxLength={120} dir="ltr" error={form.fields.reference} />
        </div>
        <Field label={`${t("notes")} (${c("optional")})`} name="notes" maxLength={500} error={form.fields.notes} />
        <div className="mz-row">
          <Button variant="primary" type="submit" disabled={form.pending}>{t("post")}</Button>
        </div>
      </Form>
    </Dialog>
    {cash.dialog}
    </>
  );
}

function CancelDialog({ companyId, voucher, onClose, onDone }: {
  companyId: string; voucher: VoucherRow | null; onClose: () => void; onDone: () => void;
}) {
  const t = useTranslations("accounting.vouchers");
  const c = useTranslations("common");
  const router = useRouter();
  const cash = useNegativeCash();
  const form = useActionForm(cash.ask(cancelVoucherAction));

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!voucher) return;
    const res = await form.submit({ companyId, voucherId: voucher.id, reason: String(new FormData(e.currentTarget).get("reason") ?? "") });
    if (res?.ok) {
      router.refresh();
      onDone();
    }
  }

  return (
    <>
    <Dialog open={!!voucher} onClose={onClose} title={`${t("cancel")} ${voucher?.number ?? ""}`} closeLabel={c("back")}>
      <Form onSubmit={onSubmit} native>
        <ErrorAlert error={form.error} refusal={form.refusal} />
        <Field as="textarea" label={t("cancelReason")} name="reason" required maxLength={400} error={form.fields.reason} />
        <div className="mz-row">
          <Button variant="danger" type="submit" disabled={form.pending}>{t("cancel")}</Button>
        </div>
      </Form>
    </Dialog>
    {cash.dialog}
    </>
  );
}
