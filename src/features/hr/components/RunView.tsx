"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useRef, useState } from "react";
import { useNegativeCash } from "@/components/NegativeCash";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { DataTable } from "@/components/ui/DataTable";
import { ConfirmDialog, FormDialog } from "@/components/ui/dialogs";
import { FixLink } from "@/components/ui/FixLink";
import { CellCheckbox, RadioGroup, Select, TextInput } from "@/components/ui/inputs";
import { Actions, Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { List, ListItem } from "@/components/ui/List";
import { Heading, Text } from "@/components/ui/text";
import { money } from "@/features/sales/components/format";
import type { DocumentPlace } from "@/lib/branch/document-default";
import { usePlace } from "@/lib/hooks/usePlace";
import type { ActionResult } from "@/lib/actions/result";
import { withReturn } from "@/lib/nav/return-path";
import type { AdjustmentKind, PayrollLine, RunDetail } from "@/types/hr";
import { adjustLineAction, approveRunAction, cancelRunAction, correctRunAction, payRunAction, recalculateRunAction } from "../actions";
import { amountText, approveChanged, owedTotal, sumMoney, typed } from "../hr-model";
import { hrErrorsOf } from "./hr-errors";
import { PayslipShare } from "./PayslipShare";
import { carryBranch, hrefWithBranch } from "@/lib/branch/current-branch";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";

type Notice = { tone: "success" | "error" | "warning"; text: string; refusal?: ActionResult<unknown>; recalc?: boolean; advances?: boolean };
const KINDS: AdjustmentKind[] = ["bonus", "penalty", "end_of_service", "other"];

/**
 * A payroll run (PRD 06 §6, carry 4): create ← review and adjust (a reason is required) ← recalculate ← approve ← pay (everything owed, or
 * the employees picked; partly) ← payslips on WhatsApp and print. An approved run is never edited: «صحّح المسير» opens a correction run
 * that holds only deltas (positive or negative). The approve is refused when the month moved under the draft (run_id/changed: someone
 * joined or left, an adjustment would drop) - recalculate first - or a net is negative. A pay nets the approved negative corrections of the
 * employee: the cash may be less than the net, and a pay may have no voucher at all; an overpayment beyond what the pay can absorb was
 * turned into an advance at the correction's approval (its advances page shows it, with «ألغِ السلفة»).
 */
export function RunView({ companyId, run, branchNames, boxes, place, can, openCorrection }: {
  companyId: string; run: RunDetail; branchNames: Record<string, string>;
  boxes: { value: string; label: string; branchId: string }[];
  /** the document's branch (R42) and the branches' names: the form starts on that branch's own, or on none and says so */
  place: DocumentPlace;
  can: { prepare: boolean; post: boolean }; openCorrection: { id: string; number: string } | null;
}) {
  const keepBranch = useKeepBranch();
  const t = useTranslations("hr.run");
  const th = useTranslations("hr.errors");
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const router = useRouter();
  const { refresh, settling } = useSettledRefresh();
  const notify = useNotify();
  const at = usePlace(place);
  const busy = useRef(false);
  const [boxMissing, setBoxMissing] = useState(false);
  const [pending, setPending] = useState<string | null>(null);
  const [adjust, setAdjust] = useState<PayrollLine | null>(null);
  const [adj, setAdj] = useState<{ kind: AdjustmentKind; amount: string; reason: string; error: string | null }>({ kind: "bonus", amount: "", reason: "", error: null });
  const once = useCreateOnce();
  /** the line's additions as the run was read last, not as they were when the dialog was opened: the one an earlier press made is among them */
  const onLine = (run.lines.find((l) => l.id === adjust?.id) ?? adjust)?.adjustmentRows ?? [];
  const [confirm, setConfirm] = useState<"approve" | "cancel" | "correct" | null>(null);
  const [reason, setReason] = useState("");
  const cash = useNegativeCash();
  const [paying, setPaying] = useState(false);
  const [payments, setPayments] = useState<string[]>([]);
  const [pickedBox, setBox] = useState<string | null>(null);
  const box = pickedBox ?? boxes.find((b) => b.branchId === place.branchId)?.value ?? "";
  const [who, setWho] = useState<"all" | "pick">("all");
  const [picked, setPicked] = useState<string[]>([]);
  const [nobody, setNobody] = useErrorState<string | null>(null);
  const draft = run.status === "draft";
  const done = run.status === "approved" || run.status === "paid";
  const correction = run.kind === "correction";
  const owedLines = run.lines.filter((l) => l.net - l.paidAmount > 0);
  const month = run.month.slice(0, 7);
  const here = keepBranch(`/${companyId}/hr/payroll/${run.id}`);
  // the run_create / recalculate warning no_salary, read from the lines themselves so it stays after a refresh (fix round 1)
  const noSalary = draft && !correction ? run.lines.filter((l) => l.salaryBasic === 0) : [];

  // one note for the run: what the last press did or was refused for
  const noteKey = `run:${run.id}`;
  const doc = () => ofThisPage(run.id, run.number);
  /** `op`: the press it answers: a warning of another press stays until it is read */
  function say(n: Notice | null, op = "") {
    if (!n) { notify.dismiss(noteKey); notify.dismiss(`${noteKey}:${op}`); return; }
    const action = n.recalc && can.prepare ? <Button onClick={() => void recalc()}>{t("recalc")}</Button>
      : n.advances ? <Button variant="ghost" href={hrefWithBranch(`/${companyId}/hr/advances`, null)}>{t("toAdvances")}</Button> : undefined;
    const more = { testId: "run-notice", refusal: n.refusal, action };
    if (n.tone === "warning") notify.warning(n.text, doc(), { ...more, key: `${noteKey}:${op}` });
    else notify[n.tone](n.text, { ...more, key: noteKey, doc: doc() });
  }

  /** One step of the run. `lost`: what a lost answer says (the pay: refresh and check before trying again). true = done. */
  async function step<T>(name: string, call: () => Promise<ActionResult<T> | undefined>, ok: (res: Extract<ActionResult<T>, { ok: true }>) => Notice | null,
    lost?: string): Promise<boolean> {
    if (busy.current) return false;
    busy.current = true;
    setPending(name);
    say(null, name);
    if (name === "recalc") notify.dismiss(`${noteKey}:approve`); // what it asked for
    const res = await call().catch(() => undefined);
    busy.current = false;
    setPending(null);
    setConfirm(null);
    if (res?.ok) { { const n = ok(res as Extract<ActionResult<T>, { ok: true }>); if (n) say(n, name); } refresh(); return true; }
    if (!res) { say({ tone: "error", text: lost ?? te("network") }); return false; }
    const changed = approveChanged(res);
    if (changed) {
      // an approver without hr.payroll.prepare cannot recalculate: he is told who can (fix round 1)
      const text = t("changed", { added: changed.added, removed: changed.removed, dropped: changed.adjustmentsDropped });
      say({ tone: "warning", text: can.prepare ? text : `${text} ${t("recalcWho")}`, recalc: can.prepare }, name);
      return false;
    }
    const errs = (res.detail as { errors?: { field?: string; code?: string; employee_id?: string }[] } | undefined)?.errors ?? [];
    const negative = errs.filter((e) => e.field === "net" && e.code === "negative");
    if (negative.length) {
      const names = negative.map((e) => run.lines.find((l) => l.employeeId === e.employee_id)?.fullName ?? "").filter(Boolean).join("، ");
      say({ tone: "error", text: t("negative", { names }) });
      return false;
    }
    say({ tone: "error", text: hrErrorsOf(th, te, res).form ?? te("UNKNOWN"), refusal: res });
    return false;
  }

  const recalc = () => step("recalc", () => recalculateRunAction({ companyId, runId: run.id }), (r) => {
    const w = (r.warnings ?? []).find((x) => x.code === "adjustments_dropped");
    return { tone: w ? "warning" : "success", text: w ? t("dropped") : t("recalculated") };
  });
  const approve = () => step("approve", () => approveRunAction({ companyId, runId: run.id }), (r) => {
    const conv = ((r.data as { advances?: unknown[] } | null)?.advances ?? []).length;
    return { tone: conv ? "warning" : "success", text: conv ? t("approvedWithAdvances", { count: conv }) : t("approved"), advances: conv > 0 };
  });
  const cancel = () => step("cancel", () => cancelRunAction({ companyId, runId: run.id, reason: reason.trim() }), () => ({ tone: "success", text: t("cancelled") }));
  const correct = () => step("correct", () => correctRunAction({ companyId, runId: run.id, reason: reason.trim() }), (r) => {
    const id = String((r.data as { id?: unknown } | null)?.id ?? "");
    notify.success(t("correctionMade"));
    router.push(carryBranch(`/${companyId}/hr/payroll/${id}`, window.location.search));
    return null;
  });
  async function pay() {
    if (!box) return setBoxMissing(true);
    if (who === "pick" && picked.length === 0) return setNobody(t("pickSomeone"));
    setPaying(false);
    setNobody(null);
    const done = await step("pay", () => cash.ask(payRunAction)({ companyId, runId: run.id, cashAccountId: box, employeeIds: who === "all" ? null : picked }), (r) => {
      const d = (r.data ?? {}) as { amount?: number; offset?: number; voucher_number?: string | null; employees?: number };
      const text = !d.voucher_number ? t("paidNoCash", { count: d.employees ?? 0 })
        : Number(d.offset ?? 0) > 0 ? t("paidNetted", { amount: money(d.amount ?? 0), offset: money(d.offset ?? 0), number: d.voucher_number }) : t("paid", { amount: money(d.amount ?? 0), number: d.voucher_number });
      setPayments((x) => [...x, text]); // its voucher and what was taken off it are written nowhere else on this page
      return { tone: "success", text };
    }, t("payLost"));
    // the selection is kept when the answer was lost or refused: the next try (after checking) is the same
    if (done) setPicked([]);
  }
  async function saveAdjustment(remove?: string) {
    if (!adjust || busy.current) return;
    if (!remove) {
      const a = typed(adj.amount);
      const okAmount = correction ? /^-?\d+(\.\d{1,2})?$/.test(a) && Number(a) !== 0 : amountText(adj.amount) !== null && Number(a) > 0;
      if (!okAmount) return setAdj((x) => ({ ...x, error: correction ? t("amountSigned") : t("amountPositive") }));
      if (!adj.reason.trim()) return setAdj((x) => ({ ...x, error: t("reasonRequired") }));
    }
    busy.current = true;
    setPending("adjust");
    say(null, "adjust"); // what was said of an earlier press is not true of this one
    const res = await adjustLineAction(remove ? { companyId, lineId: adjust.id, id: remove, remove: true }
      : once.send({ companyId, lineId: adjust.id, kind: adj.kind, amount: typed(adj.amount), reason: adj.reason.trim() }, adjust.id)).catch(() => undefined);
    busy.current = false;
    setPending(null);
    if (!remove && (once.refused(res, adjust.id) || !res)) { refresh(); if (res) return; }
    // said, with which one it is: nothing was added by this press, and an equal second one is another press
    if (replayed(res)) say({ tone: "warning", text: te("recorded.addition", { reason: adj.reason.trim(), amount: money(Number(typed(adj.amount))) }) }, "adjust");
    else if (res?.ok) say({ tone: "success", text: t(remove ? "adjustmentRemoved" : "adjustmentAdded") });
    if (res?.ok) { setAdjust(null); setAdj({ kind: "bonus", amount: "", reason: "", error: null }); refresh(); return; }
    setAdj((x) => ({ ...x, error: res ? hrErrorsOf(th, te, res).form : te("network") }));
  }

  const num = (v: number) => <bdi dir="ltr">{money(v)}</bdi>;
  return (
    <Stack gap="lg">
      {cash.dialog}
      {correction ? <Alert tone="info">{t("correctionNotice")}</Alert> : null}
      {draft ? <Text variant="meta">{t("draftNote")}</Text> : null}
      {noSalary.length > 0 ? (
        <Alert tone="warning">
          <Stack>
            <Text testId="run-no-salary">{t("noSalary", { count: noSalary.length })}</Text>
            <List>{noSalary.map((l) => (
              <ListItem key={l.id}><Link href={keepBranch(withReturn(`/${companyId}/hr/employees/${l.employeeId}`, here))}><bdi>{l.fullName}</bdi></Link></ListItem>
            ))}</List>
          </Stack>
        </Alert>
      ) : null}
      {run.exchangeRate ? <Text variant="meta">{draft ? t("rateDraft", { rate: run.exchangeRate }) : t("rateApproved", { rate: run.exchangeRate })}</Text> : null}
      <Actions>
        {draft && can.prepare ? <Button onClick={() => void recalc()} pending={pending === "recalc" || settling} data-testid="run-recalc">{t("recalc")}</Button> : null}
        {draft && can.post ? <Button variant="primary" pending={settling} onClick={() => setConfirm("approve")} data-testid="run-approve">{t("approve")}</Button> : null}
        {done && can.post && owedLines.length > 0 ? <Button variant="primary" icon="cash" pending={settling} onClick={() => setPaying(true)} data-testid="run-pay">{t("pay")}</Button> : null}
        {done && can.prepare && !correction && !openCorrection ? <Button disabled={settling} onClick={() => { setReason(""); setConfirm("correct"); }} data-testid="run-correct">{t("correct")}</Button> : null}
        {openCorrection ? <Button variant="ghost" href={keepBranch(`/${companyId}/hr/payroll/${openCorrection.id}`)}>{t("openCorrection", { number: openCorrection.number })}</Button> : null}
        {draft && can.prepare ? <Button variant="danger" disabled={settling} onClick={() => { setReason(""); setConfirm("cancel"); }}>{t("cancel")}</Button> : null}
      </Actions>
      {draft && !can.post ? <Text variant="meta">{t("approveWho")}</Text> : null}
      {payments.length > 0 ? <Alert tone="info"><Stack>{payments.map((x) => <Text key={x} testId="run-payment">{x}</Text>)}</Stack></Alert> : null}
      <DataTable label={t("lines")} rows={run.lines} rowKey={(l) => l.id} rowAttrs={(l) => ({ "data-testid": `line-${l.employeeCode}` })} columns={[
        { key: "name", header: t("employee"), kind: "name", rowHeader: true, cell: (l) => <bdi>{l.fullName}</bdi> },
        { key: "branch", header: t("branch"), hidden: run.branchId !== null, cell: (l) => <bdi>{branchNames[l.branchId] ?? "—"}</bdi> },
        { key: "days", header: t("days"), kind: "num", hidden: correction, cell: (l) => <bdi dir="ltr">{l.daysServed}</bdi> },
        { key: "basic", header: t("basic"), kind: "num", hidden: correction, cell: (l) => num(l.basic) },
        { key: "plus", header: t("plus"), kind: "num", hidden: correction, cell: (l) => <bdi dir="ltr">{money(sumMoney([l.overtime, l.allowances]))}</bdi> },
        { key: "minus", header: t("minus"), kind: "num", hidden: correction, cell: (l) => <bdi dir="ltr">{money(sumMoney([l.absence, l.late, l.deductions]))}</bdi> },
        { key: "adj", header: t("adjustments"), kind: "num", cell: (l) => num(l.adjustments) },
        { key: "adv", header: t("advances"), kind: "num", hidden: correction, cell: (l) => num(l.advances) },
        { key: "net", header: t("net"), kind: "num", cell: (l) => <bdi dir="ltr" data-testid={`net-${l.employeeCode}`}>{money(l.net)}</bdi> },
        { key: "paid", header: t("paidCol"), kind: "num", hidden: !done, cell: (l) => num(l.paidAmount) },
        { key: "act", header: t("actions"), kind: "actions", cell: (l) => (draft && can.prepare
          ? <Button disabled={settling} onClick={() => { setAdj({ kind: correction ? "other" : "bonus", amount: "", reason: "", error: null }); setAdjust(l); }} data-testid={`adjust-${l.employeeCode}`}>{t("adjust")}</Button>
          : done ? <PayslipShare companyId={companyId} runId={run.id} lineId={l.id} name={l.fullName} month={month} phone={l.phone}
              phoneHref={keepBranch(withReturn(`/${companyId}/hr/employees/${l.employeeId}`, here))} /> : "") },
      ]} footer={{ name: t("total"), adj: <bdi dir="ltr">{money(sumMoney(run.lines.map((l) => l.adjustments)))}</bdi>,
        net: <bdi dir="ltr" data-testid="run-net">{money(sumMoney(run.lines.map((l) => l.net)))}</bdi> }} />

      <FormDialog open={adjust !== null} title={t("adjustTitle", { name: adjust?.fullName ?? "" })} onClose={() => setAdjust(null)}
        onSubmit={(e) => { e.preventDefault(); void saveAdjustment(); }} pending={pending === "adjust"} error={adj.error} submitLabel={t("addAdjustment")} cancelLabel={c("cancel")}>
        <RecordedBefore answer={once.earlierOf(adjust?.id)} />
        {onLine.length > 0 ? (
          <Stack>
            <Heading>{t("existing")}</Heading>
            <List>{onLine.map((a) => (
              <ListItem key={a.id}>
                <Text>{t(`kind.${a.kind}`)}: <bdi dir="ltr">{money(a.amount)}</bdi> — <bdi>{a.reason}</bdi></Text>
                <Button variant="ghost" onClick={() => void saveAdjustment(a.id)}>{t("remove")}</Button>
              </ListItem>
            ))}</List>
          </Stack>
        ) : null}
        <Select label={t("kindLabel")} value={adj.kind} onChange={(e) => setAdj((x) => ({ ...x, kind: e.target.value as AdjustmentKind, error: null }))}
          options={KINDS.map((k) => ({ value: k, label: t(`kind.${k}`) }))} />
        <TextInput label={correction ? t("deltaAmount") : t("amount")} hint={correction ? t("deltaHint") : undefined} inputMode="decimal" dir="ltr" autoComplete="off"
          value={adj.amount} onChange={(e) => setAdj((x) => ({ ...x, amount: e.target.value, error: null }))} data-testid="adjust-amount" />
        <TextInput label={t("reason")} value={adj.reason} maxLength={400} onChange={(e) => setAdj((x) => ({ ...x, reason: e.target.value, error: null }))} data-testid="adjust-reason" />
      </FormDialog>

      <FormDialog open={paying} title={t("payTitle")} error={nobody} onClose={() => { setPaying(false); setBoxMissing(false); setNobody(null); }} onSubmit={(e) => { e.preventDefault(); void pay(); }} pending={pending === "pay"}
        submitLabel={t("payConfirm", { amount: money(owedTotal(who === "all" ? owedLines : owedLines.filter((l) => picked.includes(l.employeeId)))) })}
        cancelLabel={c("cancel")} submitDisabled={boxes.length === 0}>
        <Select label={t("box")} value={box} onChange={(e) => { setBoxMissing(false); setBox(e.target.value); }}
          error={boxMissing && !box ? at.chooseBox : undefined} hint={at.boxHint(box, boxes)}
          options={[...(box || boxes.length === 0 ? [] : [{ value: "", label: at.chooseBox }]), ...boxes.map((b) => ({ value: b.value, label: at.label(b.label, b.branchId) }))]} />
        {boxes.length === 0 ? <Alert tone="warning" action={<FixLink fix={{ id: "cash" }} />}>{t("noBox")}</Alert> : null}
        <RadioGroup legend={t("payWho")} name="pay-who" value={who} onChange={(v) => { setNobody(null); setWho(v as "all" | "pick"); }}
          options={[{ value: "all", label: t("payAll", { count: owedLines.length }) }, { value: "pick", label: t("payPick") }]} />
        {who === "pick" ? owedLines.map((l) => (
          <CellCheckbox key={l.id} label={`${l.fullName} — ${money(owedTotal([l]))}`} checked={picked.includes(l.employeeId)}
            onChange={(on) => { setNobody(null); setPicked((p) => (on ? [...p, l.employeeId] : p.filter((x) => x !== l.employeeId))); }} />
        )) : null}
        <Text variant="meta">{t("payNote")}</Text>
      </FormDialog>

      <ConfirmDialog open={confirm === "approve"} tone="warning" title={t("approveTitle")} onClose={() => setConfirm(null)} onConfirm={() => void approve()}
        confirmLabel={t("approve")} cancelLabel={c("cancel")} pending={pending === "approve"}>
        <Text>{t("approveDetail")}</Text>
      </ConfirmDialog>
      <ConfirmDialog open={confirm === "cancel" || confirm === "correct"} tone={confirm === "cancel" ? "danger" : "warning"}
        title={confirm === "cancel" ? t("cancelTitle") : t("correctTitle")} onClose={() => setConfirm(null)}
        onConfirm={() => void (confirm === "cancel" ? cancel() : correct())} confirmLabel={confirm === "cancel" ? t("cancel") : t("correct")} cancelLabel={c("back")}
        pending={pending === "cancel" || pending === "correct"} reason={{ label: t("reason"), value: reason, onChange: setReason, required: true }}>
        <Text>{confirm === "cancel" ? t("cancelDetail") : t("correctDetail")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
