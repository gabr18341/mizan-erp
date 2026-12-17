"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { FixLink } from "@/components/ui/FixLink";
import { Actions, Stack } from "@/components/ui/layout";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Text } from "@/components/ui/text";
import { money } from "@/features/sales/components/format";
import type { ActionResult } from "@/lib/actions/result";
import type { AdvanceDetail } from "@/types/hr";
import { cancelAdvanceAction, postponeInstallmentAction } from "../actions";
import { hrMessage } from "./hr-errors";

const tone = (s: string) => (s === "deducted" ? "posted" : s === "postponed" ? "draft" : "neutral");

/**
 * An advance's schedule and its two actions (H6, carry 4 and 6): «أجّل القسط» on a scheduled installment of an active advance (with a
 * reason; a new one is added after the last), and «ألغِ السلفة»: by its voucher (voucher_cancel, cash.vouchers.post) when it was paid from a
 * box, or advance_cancel when it is an overpayment a correction turned into an advance (no voucher). Once an installment was deducted by a
 * payroll the cancel is refused (IN_USE has_deductions): the screen says what to do instead.
 */
export function AdvanceActions({ companyId, advance, canPostpone, canCancel }: { companyId: string; advance: AdvanceDetail; canPostpone: boolean; canCancel: boolean }) {
  const t = useTranslations("hr.advance");
  const th = useTranslations("hr.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const router = useRouter();
  const busy = useRef(false);
  const [postpone, setPostpone] = useState<string | null>(null);
  const [cancel, setCancel] = useState(false);
  const [reason, setReason] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<{ text: string; refusal?: ActionResult<unknown> } | null>(null);
  const active = advance.status === "active";

  async function act(kind: "postpone" | "cancel") {
    if (busy.current) return;
    busy.current = true;
    setPending(true);
    const res = kind === "postpone"
      ? await postponeInstallmentAction({ companyId, installmentId: postpone ?? "", reason: reason.trim() }).catch(() => undefined)
      : await cancelAdvanceAction({ companyId, advanceId: advance.id, voucherId: advance.voucherId, reason: reason.trim() }).catch(() => undefined);
    busy.current = false;
    setPending(false);
    setPostpone(null);
    setCancel(false);
    setReason("");
    if (res?.ok) { setError(null); router.refresh(); return; }
    setError({ text: res ? hrMessage(th, te, res) ?? te("UNKNOWN") : te("network"), refusal: res });
  }

  return (
    <Stack>
      {error ? <Alert tone="error" action={<FixLink refusal={error.refusal} />}><span data-testid="hr-error">{error.text}</span></Alert> : null}
      <DataTable label={t("schedule")} rows={advance.schedule} rowKey={(i) => i.id} rowAttrs={(i) => ({ "data-testid": `inst-${i.seq}` })} columns={[
        { key: "seq", header: t("seq"), cell: (i) => <bdi dir="ltr">{i.seq}</bdi> },
        { key: "month", header: t("month"), cell: (i) => <bdi dir="ltr">{i.month.slice(0, 7)}</bdi> },
        { key: "amount", header: t("installment"), kind: "num", cell: (i) => <bdi dir="ltr">{money(i.amount)}</bdi> },
        { key: "status", header: t("state"), cell: (i) => <StatusBadge tone={tone(i.status)}>{t(`instStatus.${i.status}`)}</StatusBadge> },
        { key: "note", header: t("reason"), cell: (i) => (i.postponeReason ? <bdi>{i.postponeReason}</bdi> : "") },
        { key: "act", header: t("actions"), kind: "actions", hidden: !(canPostpone && active), cell: (i) => (i.status === "scheduled"
          ? <Button onClick={() => { setReason(""); setPostpone(i.id); }} data-testid={`postpone-${i.seq}`}>{t("postpone")}</Button> : "") },
      ]} />
      {active && canCancel ? (
        <Actions><Button variant="danger" onClick={() => { setReason(""); setCancel(true); }} data-testid="advance-cancel">{t("cancel")}</Button></Actions>
      ) : null}
      {active && !canCancel ? <Text variant="meta">{advance.voucherId ? t("cancelWhoVoucher") : t("cancelWho")}</Text> : null}
      <ConfirmDialog open={postpone !== null} tone="warning" title={t("postponeTitle")} onClose={() => setPostpone(null)} onConfirm={() => void act("postpone")}
        confirmLabel={t("postpone")} cancelLabel={c("cancel")} pending={pending} reason={{ label: t("reason"), value: reason, onChange: setReason, required: true }}>
        <Text>{t("postponeDetail")}</Text>
      </ConfirmDialog>
      <ConfirmDialog open={cancel} tone="danger" title={t("cancelTitle")} onClose={() => setCancel(false)} onConfirm={() => void act("cancel")}
        confirmLabel={t("cancel")} cancelLabel={c("back")} pending={pending} reason={{ label: t("reason"), value: reason, onChange: setReason, required: true }}>
        <Text>{advance.voucherId ? t("cancelDetailVoucher") : t("cancelDetailConverted")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
