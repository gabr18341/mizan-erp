"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useId, useState } from "react";
import type { FormEvent } from "react";
import { FixLink } from "@/components/ui/FixLink";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Dialog } from "@/components/ui/Dialog";
import { Field } from "@/components/ui/Field";
import { useActionForm } from "@/lib/hooks/useActionForm";
import type { ActionResult } from "@/lib/actions/result";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { useNotify } from "@/lib/hooks/useNotify";
import { ErrorAlert, PageState, WarningAlert } from "@/components/ui/Alert";
import { Form } from "@/components/ui/Form";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { applyOpeningAction, openingStateAction, undoOpeningAction, validateOpeningAction } from "../actions";
import { keyOfSent, sentKeys } from "./line-index";
import { parseOpeningText } from "./opening-text";
import dynamic from "next/dynamic";
import { today } from "./format-lite";
import {
  OPENING_BATCH_SIZE,
  OPENING_MAX_BATCHES,
  applyOpeningBalances,
  incompletePreviousOf,
  findPreviousIncomplete,
  undoAnnouncement,
  undoOutcome,
  undoRefusal,
  conflictBlocksResume,
  planOpeningImport,
  rowsLocked,
  saveImport,
  settleStop,
  stopCause,
} from "./opening-import";
import type { BatchCall, BatchResult, OpeningPlan, OpeningWarningData, PreviousIncomplete, RowError, UndoOutcome, UndoTarget } from "./opening-import";

// Shown only after «افحص» or «طبّق»: loaded then, with the money formatting (decimal.js) they need, so neither is in the page's
// first load (review C1, bundle budget). The «افحص» step itself (opening-check.ts) is imported when the button is pressed.
const OpeningChecked = dynamic(() => import("./OpeningWarning").then((m) => m.OpeningChecked));
const OpeningWarning = dynamic(() => import("./OpeningWarning").then((m) => m.OpeningWarning));

type Row = { key: number; accountCode: string; branch: string; debit: string; credit: string };
type SentRow = { accountCode: string; branch?: string; debit: string; credit: string };
const blank = (key: number): Row => ({ key, accountCode: "", branch: "", debit: "", credit: "" });

/** Where the import stands. `stopped` keeps the plan: «تابع الاستيراد» resumes from `nextBatch` with the same import id. */
export type OpeningPhase =
  | { kind: "idle" }
  | { kind: "checking" }
  | { kind: "checked"; difference: string; warnings: OpeningWarningData[]; nextBatch: number }
  | { kind: "applying"; batchNo: number; batchCount: number }
  | { kind: "stopped"; nextBatch: number; batchCount: number; failure?: BatchResult }
  | { kind: "done"; /** «applied in entry N»: the only place that names it */ text: string; warnings: { code: string }[] };

/**
 * Opening balances (accountant): type or paste rows (account code, branch code, debit, credit); «افحص» validates every
 * batch (at most 900 rows each) and lists row errors and the difference that goes to 3214; «طبّق» posts one entry per
 * batch, in order, showing «الدفعة 2 من 5». An interrupted import resumes («تابع الاستيراد») with the same import id, so
 * nothing is posted twice. The owner can undo the whole opening of the year («تراجع عن الأرصدة الافتتاحية»).
 */
export function OpeningBalances({ companyId, blockedCodes = [], controlCodes = [], controlFeeds = {}, isOwner = false, hasOpening = false, previousIncomplete = null,
  batchSize, preview }: {
  companyId: string;
  /** Codes the RPC refuses as opening rows (3213, 3214, 1155): flagged before sending; the RPC still decides. */
  blockedCodes?: string[];
  /** Control accounts (accounts.is_control): refused as a row with their own message; the server stays the authority. */
  controlCodes?: string[];
  /** Which screen feeds each control account by code (review M9): its fix link is the only one offered. */
  controlFeeds?: Record<string, "stock" | "customers" | "suppliers">;
  isOwner?: boolean;
  /** The current year already has posted opening entries (the undo is offered to the owner). */
  hasOpening?: boolean;
  /** T002C: an import of an earlier fiscal year stopped before its last batch (read when the page opens). */
  previousIncomplete?: PreviousIncomplete | null;
  /** Rows per batch; defaults to 900. Only the e2e server passes a smaller value. */
  batchSize?: number;
  /** Design preview only: render one of the import states with sample rows. */
  preview?: { phase: OpeningPhase; rows?: SentRow[]; undoOpen?: boolean; blocked?: boolean };
}) {
  const t = useTranslations("accounting.opening");
  const tf = useTranslations("errors.field");
  const c = useTranslations("common");
  const ids = useId();
  const router = useRouter();
  const notify = useNotify();
  const check = useActionForm(validateOpeningAction);
  const apply = useActionForm(applyOpeningAction);
  const { message } = useErrorMessages();
  const initialRows = preview?.rows?.map((r, i) => ({ key: i, accountCode: r.accountCode, branch: r.branch ?? "", debit: r.debit, credit: r.credit }));
  const [rows, setRows] = useState<Row[]>(initialRows ?? [blank(0), blank(1)]);
  const [nextKey, setNextKey] = useState(initialRows?.length ?? 2);
  const [paste, setPaste] = useState("");
  const [confirming, setConfirming] = useState(false);
  const [undoing, setUndoing] = useState(!!preview?.undoOpen);
  const [undone, setUndone] = useState<UndoOutcome | null>(null);
  // T002D: the year the undo will reverse, from a fresh read when the dialog opens (a stale page could name another)
  const [announced, setAnnounced] = useState<UndoTarget | null>(null);
  const stateRead = useActionForm(openingStateAction);
  const [rowErrors, setRowErrors] = useErrorState<RowError[]>([]);
  const [failure, setFailure] = useErrorState<BatchResult | undefined>(undefined);
  const [alreadyApplied, setAlreadyApplied] = useState(false);
  const [tooMany, setTooMany] = useErrorState(false);
  const [phase, setPhase] = useErrorState<OpeningPhase>(preview?.phase ?? { kind: "idle" }, (p) => p.kind === "stopped");
  const [plan, setPlan] = useState<OpeningPlan<SentRow> | null>(null);
  const [resumed, setResumed] = useState(false);
  // the plan continues an import saved in this browser (its id was used before)
  const [planResumed, setPlanResumed] = useState(false);
  // an earlier import of these rows cannot be continued: review the opening entries before importing again
  const [blockedResume, setBlockedResume] = useState(!!preview?.blocked);
  // Which on-screen row each sent row is, frozen at check (server {row: n} counts over the sent list).
  const [submittedKeys, setSubmittedKeys] = useState<number[]>([]);

  const isSent = (r: Row) => !!(r.accountCode || r.debit || r.credit);
  const sentRows = (): SentRow[] => rows.filter(isSent)
    .map((r) => ({ accountCode: r.accountCode.trim(), branch: r.branch.trim() || undefined, debit: r.debit, credit: r.credit }));

  const validateBatch: BatchCall<SentRow> = (p) => check.submit({ companyId, ...p });
  const applyBatch: BatchCall<SentRow> = (p) => apply.submit({ companyId, ...p });

  /** The import state as the server sees it now (null when it cannot be read: the dialog then names what the page knows). */
  async function readPrevious(): Promise<PreviousIncomplete | null | undefined> {
    const r = await stateRead.submit({ companyId });
    if (!r?.ok) return undefined;
    const d = r.data as { batches: { importId: string; fiscalYearId: string; batchCount: number }[];
                          years: { id: string; startDate: string; endDate: string }[] };
    return findPreviousIncomplete(d.batches, d.years, today());
  }

  async function openUndo() {
    setUndone(null);
    setAnnounced(undoAnnouncement(prevBlock ?? null, today()));   // what the page knows, until the fresh read answers
    setUndoing(true);
    const fresh = await readPrevious();
    if (fresh !== undefined) setAnnounced(undoAnnouncement(fresh, today()));
  }

  function reset() {
    setRowErrors([]); setFailure(undefined); setAlreadyApplied(false); setTooMany(false); setUndone(null); setResumed(false);
    setBlockedResume(false);
  }

  /** Any edit after a check invalidates it (the plan describes the rows that were checked). */
  function edited() {
    if (phase.kind === "checked" || phase.kind === "done") { setPhase({ kind: "idle" }); setPlan(null); }
  }

  async function onCheck() {
    reset();
    const sent = sentRows();
    setSubmittedKeys(sentKeys(rows, isSent, (r) => r.key));
    // Row errors the browser can see without asking (system accounts); 1-based over the sent rows, like the RPC's.
    const local = sent.flatMap((r, i) => (blockedCodes.includes(r.accountCode) ? [{ row: i + 1, field: "account", code: "not_allowed" }]
      : controlCodes.includes(r.accountCode) ? [{ row: i + 1, field: "account", code: "control_account" }] : []));
    if (local.length) { setRowErrors(local); setPhase({ kind: "idle" }); return; }
    if (!sent.length) { setFailure({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "rows", code: "invalid" }] } }); return; }
    if (planOpeningImport(sent, { batchSize: batchSize ?? OPENING_BATCH_SIZE }).batchCount > OPENING_MAX_BATCHES) { setTooMany(true); return; }
    setPhase({ kind: "checking" });
    // a saved import the server no longer accepts is forgotten and BLOCKS this check (never silently re-planned)
    const { checkOpeningImport } = await import("./opening-check");
    const { plan: p, outcome: out, resumed: saved, blocked } = await checkOpeningImport(companyId, sent, batchSize ?? OPENING_BATCH_SIZE, validateBatch);
    if (blocked) {
      setPlan(null);
      setBlockedResume(true);
      setPhase({ kind: "idle" });
      return;
    }
    setPlan(p);
    setPlanResumed(!!saved);
    if (!out.ok) {
      setRowErrors(out.rowErrors);
      setAlreadyApplied(out.alreadyApplied);
      setFailure(out.failure);
      setPhase({ kind: "idle" });
      return;
    }
    const next = Math.min(out.resumeFrom, p.batchCount);
    if (out.resumeFrom > 1) {
      // the same rows were being imported in this browser and did not finish: resume with the same import id
      setResumed(true);
      setPhase({ kind: "stopped", nextBatch: next, batchCount: p.batchCount });
      return;
    }
    setPhase({ kind: "checked", difference: out.difference, warnings: out.warnings, nextBatch: 1 });
  }

  async function run(from: number) {
    if (!plan) return;
    reset();
    saveImport(companyId, { importId: plan.importId, fingerprint: plan.fingerprint, batchSize: plan.batchSize, batchCount: plan.batchCount, applied: from - 1 });
    const out = await applyOpeningBalances(plan, applyBatch, {
      from,
      onProgress: (batchNo, batchCount) => setPhase({ kind: "applying", batchNo, batchCount }),
      onApplied: (batchNo) => saveImport(companyId, { importId: plan.importId, fingerprint: plan.fingerprint, batchSize: plan.batchSize, batchCount: plan.batchCount, applied: batchNo }),
    });
    if (out.status === "done") {
      saveImport(companyId, null);
      const data = out.last.data as { number?: string; warnings?: { code: string }[] };
      const text = plan.batchCount > 1 ? t("appliedMany", { count: plan.batchCount, number: data.number ?? "" }) : t("applied", { number: data.number ?? "" });
      setPhase({ kind: "done", text, warnings: data.warnings ?? [] });
      notify.success(text);
      router.refresh();
      return;
    }
    setRowErrors(out.rowErrors);
    // settleStop decides and forgets the saved import for every case but "stopped" (opening-import.ts)
    const how = settleStop(companyId, out);
    if (how === "conflict" && conflictBlocksResume({ resumed: planResumed, from, nextBatch: out.nextBatch })) {
      setPlan(null);
      setRowErrors([]);
      setBlockedResume(true);
      setPhase({ kind: "idle" });
      return;
    }
    if (how === "conflict" || how === "edit") {
      // conflict: the import is not ours any more; edit: batch 1 definitely refused, nothing of it in the books
      setPlan(null);
      setFailure(out.failure);
      setPhase({ kind: "idle" });
      return;
    }
    if (how === "duplicate") {
      setAlreadyApplied(true);
      setPhase({ kind: "idle" });
      return;
    }
    setPhase({ kind: "stopped", nextBatch: out.nextBatch, batchCount: plan.batchCount, failure: out.failure });
    if (out.applied > from - 1) router.refresh();
  }

  // the control accounts the refused rows name, and the screens that feed them (the sent rows, 1-based as the errors)
  const sentNow = rows.filter(isSent);
  const controlKinds = [...new Set(rowErrors.filter((e) => e.code === "control_account")
    .map((e): "stock" | "customers" | "suppliers" | "unknown" => controlFeeds[sentNow[e.row - 1]?.accountCode.trim() ?? ""] ?? "unknown"))];
  // a liability control account (suppliers or another payable): its opening has no screen in this release (T005 adds the suppliers'),
  // so it gets a sentence that says so instead of a dead link (N4a re-review N4)
  const suppliersControl = controlKinds.includes("suppliers");
  const controlFixes = controlKinds
    .flatMap((k) => (k === "stock" ? ["stockOpening" as const] : k === "customers" ? ["customers" as const] : k === "unknown" ? ["stockOpening" as const, "customers" as const] : []));
  const errText = (e: RowError) => (e.code === "control_account" ? t("controlAccount") : tf.has(e.code) ? tf(e.code) : tf("invalid"));
  const update = (key: number, patch: Partial<Row>) => { edited(); setRows((rs) => rs.map((r) => (r.key === key ? { ...r, ...patch } : r))); };
  const uiRow = (sentRow: number) => {
    const key = keyOfSent(submittedKeys, sentRow, 1);
    return key === undefined ? sentRow : rows.findIndex((r) => r.key === key) + 1;
  };
  const failText = (r: BatchResult | undefined): string | null => {
    if (!r || r.ok) return null;
    if (r.code === "NETWORK") return null;   // shown as the interrupted state
    return message(r as never);
  };
  const busy = phase.kind === "checking" || phase.kind === "applying";
  // part of the import is in the books: the rest is applied as checked, so the rows cannot change here
  const locked = rowsLocked(phase);
  // T002C: an incomplete import of an earlier fiscal year blocks every new opening until the owner undoes it
  const prevFailure = incompletePreviousOf(phase.kind === "stopped" ? phase.failure : failure);
  const prevBlock = prevFailure ?? previousIncomplete;
  // rows, paste, check, apply and resume are all closed while the block shows
  const frozen = busy || locked || !!prevBlock;
  const cause = phase.kind === "stopped" ? stopCause(phase.failure) : null;
  const serverError = prevFailure ? null
    : cause ? t(`stoppedBecause.${cause}`)
    : phase.kind === "stopped" ? failText(phase.failure) : failText(failure)
    ?? (failure && !failure.ok && failure.code === "NETWORK" ? message({ ok: false, code: "UNKNOWN" }) : null);
  // the refusal that sentence says, for its fix (a closed January: the owner reopens it; nav N3)
  const shown = cause ? undefined : phase.kind === "stopped" ? phase.failure : failure;
  const serverRefusal = shown && !shown.ok && shown.code !== "NETWORK" ? (shown as ActionResult<unknown>) : null;

  return (
    <div className="mz-stack mz-stack--lg">
      <p className="mz-body">{t("intro")}</p>
      <ErrorAlert error={serverError} refusal={serverRefusal} />
      {prevBlock ? (
        <PageState tone="error" action={isOwner ? (
          <Button variant="danger" disabled={busy} onClick={() => void openUndo()}>{t("undo")}</Button>
        ) : undefined}>
          <span data-testid="opening-previous-incomplete">
            {t(isOwner ? "previousIncompleteOwner" : "previousIncompleteMember",
              { year: prevBlock.fiscalYear.slice(0, 4), applied: prevBlock.applied, count: prevBlock.batchCount })}
          </span>
        </PageState>
      ) : null}
      {blockedResume ? (
        <PageState tone="error" action={<Button onClick={() => setBlockedResume(false)}>{t("resumeBlockedAck")}</Button>}>
          <span data-testid="opening-resume-blocked">{t("resumeBlocked")}</span>
        </PageState>
      ) : null}
      <ErrorAlert error={tooMany ? t("tooManyRows", { max: OPENING_MAX_BATCHES * (batchSize ?? OPENING_BATCH_SIZE) }) : null} />
      {undone !== null ? (
        <WarningAlert testId="opening-undone">
          <>
            {undone.kind === "previous"
              ? (undone.remainingYear ? t("undonePreviousOnly", { year: undone.year, count: undone.count }) : t("undonePrevious", { year: undone.year, count: undone.count }))
              : t("undone", { count: undone.count })}
            {undone.differs ? <>{" "}{t("undoneDiffers", { year: undone.year })}</> : null}
            {undone.remainingYear ? <>{" "}{t("undoneAnotherRemains", { year: undone.remainingYear })}</> : null}
            {undone.kind === "previous" && !undone.remainingYear && hasOpening ? <>{" "}{t("undoneSecondNeeded")}</> : null}
          </>
        </WarningAlert>
      ) : null}
      {phase.kind === "done" ? <Banner tone="info"><span data-testid="opening-applied">{phase.text}</span></Banner> : null}
      {phase.kind === "done" ? <OpeningWarning companyId={companyId} warnings={phase.warnings as never} /> : null}
      {alreadyApplied ? <WarningAlert>{t("alreadyApplied")}</WarningAlert> : null}
      {phase.kind === "checked" ? <OpeningChecked difference={phase.difference} /> : null}
      {phase.kind === "checked" ? <OpeningWarning companyId={companyId} warnings={phase.warnings as never} /> : null}
      {phase.kind === "checking" ? <Banner tone="info">{t("checking")}</Banner> : null}
      {phase.kind === "applying" ? (
        <Banner tone="info">
          <span data-testid="opening-progress">{t("progress", { n: phase.batchNo, count: phase.batchCount })}</span>
          {" — "}{t("progressHint")}
        </Banner>
      ) : null}
      {phase.kind === "stopped" ? (
        <Banner tone="warn" action={
          <Button variant="primary" disabled={busy || !!prevBlock || (!plan && !preview)} onClick={() => run(phase.nextBatch)}>{t("resume")}</Button>
        }>
          <span data-testid="opening-interrupted">
            {resumed ? t("resumeFound", { next: phase.nextBatch, count: phase.batchCount })
              : phase.nextBatch === 1 ? t("incompleteFirst", { count: phase.batchCount })
              : t("incomplete", { applied: phase.nextBatch - 1, count: phase.batchCount, next: phase.nextBatch })}
          </span>
        </Banner>
      ) : null}
      {locked ? <Banner tone="info"><span data-testid="opening-locked">{t(phase.kind === "stopped" && phase.nextBatch === 1 ? "lockedHintFirst" : "lockedHint")}</span></Banner> : null}
      {rowErrors.length ? (
        // C36 (nav N3, N4): a stock control account's balance comes from the opening stock screen, the customers' from each customer's page
        <PageState tone="error" action={controlFixes.length > 0 ? <>{controlFixes.map((id) => <FixLink key={id} fix={{ id }} />)}</> : undefined}>
          <ul className="mz-list" style={{ gap: 0 }}>
            {rowErrors.map((e, i) => (
              <li key={i} style={{ padding: 0, border: 0 }}>{t("rowError", { n: uiRow(e.row), message: errText(e) })}</li>
            ))}
          </ul>
          {suppliersControl ? <p className="mz-body">{t("controlSuppliers")}</p> : null}
        </PageState>
      ) : null}

      <Card>
        <div className="mz-stack">
          <Field as="textarea" label={t("paste")} hint={t("pasteHint")} value={paste} dir="ltr" disabled={frozen}
            onChange={(e) => setPaste(e.target.value)} />
          <div className="mz-row">
            <Button disabled={!paste.trim() || frozen} onClick={() => {
              const parsed = parseOpeningText(paste);
              edited();
              setRows(parsed.map((r, i) => ({ key: nextKey + i, accountCode: r.accountCode, branch: r.branch ?? "", debit: r.debit ?? "", credit: r.credit ?? "" })));
              setNextKey((k) => k + parsed.length);
              setPaste("");
            }}>{t("parse")}</Button>
          </div>
        </div>
      </Card>

      <Card>
        <div className="mz-table-wrap">
          <table className="mz-table mz-table--dense">
            <thead>
              <tr>
                <th scope="col">#</th>
                <th scope="col">{t("account")}</th>
                <th scope="col">{t("branch")}</th>
                <th scope="col">{t("debit")}</th>
                <th scope="col">{t("credit")}</th>
                <th scope="col"><span className="mz-sr">{t("removeRow", { n: "" })}</span></th>
              </tr>
            </thead>
            <tbody>
              {rows.map((r, i) => {
                const n = i + 1;
                const bad = rowErrors.some((e) => keyOfSent(submittedKeys, e.row, 1) === r.key);
                return (
                  <tr key={r.key} className={bad ? "is-selected" : undefined}>
                    <td><span className="mz-code">{n}</span></td>
                    {(["accountCode", "branch", "debit", "credit"] as const).map((f) => (
                      <td key={f}>
                        <label className="mz-sr" htmlFor={`${ids}-${f}-${r.key}`}>
                          {t(f === "accountCode" ? "account" : f)} {n}
                        </label>
                        <input id={`${ids}-${f}-${r.key}`} className="mz-field__input" dir="ltr" autoComplete="off"
                          inputMode={f === "debit" || f === "credit" || f === "accountCode" ? "decimal" : undefined}
                          aria-invalid={bad ? true : undefined} disabled={frozen}
                          value={r[f]} onChange={(e) => update(r.key, { [f]: e.target.value })} style={{ minWidth: 110 }} />
                      </td>
                    ))}
                    <td>
                      <Button variant="ghost" disabled={rows.length <= 1 || frozen} onClick={() => { edited(); setRows((rs) => rs.filter((x) => x.key !== r.key)); }}>
                        <span aria-hidden="true">×</span><span className="mz-sr">{t("removeRow", { n })}</span>
                      </Button>
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
        <div className="mz-row" style={{ marginBlockStart: "var(--space-4)" }}>
          <Button disabled={frozen} onClick={() => { edited(); setRows((rs) => [...rs, blank(nextKey)]); setNextKey((k) => k + 1); }}>{t("addRow")}</Button>
        </div>
      </Card>

      <div className="mz-row">
        <Button disabled={frozen || blockedResume || !!prevBlock} onClick={onCheck}>{t("check")}</Button>
        <Button variant="primary" disabled={phase.kind !== "checked" || busy || !!prevBlock} onClick={() => setConfirming(true)}>
          {t("apply")}
        </Button>
        {isOwner && !prevBlock && (hasOpening || preview?.undoOpen) ? (
          <Button variant="danger" disabled={busy} onClick={() => void openUndo()}>{t("undo")}</Button>
        ) : null}
      </div>

      <Dialog open={confirming} onClose={() => setConfirming(false)} title={t("apply")} closeLabel={c("back")}>
        <div className="mz-stack">
          <p className="mz-body">
            {plan && plan.batchCount > 1 ? t("applyConfirmBatches", { count: plan.batchCount }) : t("applyConfirm")}
          </p>
          <div className="mz-row">
            <Button variant="primary" disabled={busy} onClick={() => {
              setConfirming(false);
              void run(phase.kind === "checked" ? phase.nextBatch : 1);
            }}>{t("apply")}</Button>
          </div>
        </div>
      </Dialog>

      <UndoDialog companyId={companyId} open={undoing} previousYear={announced?.kind === "previous" ? announced.year : undefined}
        onClose={() => setUndoing(false)} onDone={async (data) => {
        setUndoing(false);
        saveImport(companyId, null);
        setPlan(null);
        reset();
        setPhase({ kind: "idle" });
        // the result names the year undone (an earlier one first); compare with what was announced and read again what
        // remains (another incomplete earlier import blocks the next opening); the page re-reads its state on refresh
        const remaining = await readPrevious();
        const out = undoOutcome(announced, data, remaining ?? null, today());
        // plainly undone: said and gone; anything still to do stays until he closes it
        if (out.kind !== "previous" && !out.differs && !out.remainingYear) notify.success(t("undone", { count: out.count }), { testId: "opening-undone" });
        else setUndone(out);
        router.refresh();
      }} />
    </div>
  );
}

/** Owner only: reverses every opening entry of the year (the RPC checks the role and the reason). */
function UndoDialog({ companyId, open, previousYear, onClose, onDone }: {
  companyId: string; open: boolean; previousYear?: string; onClose: () => void; onDone: (result: unknown) => void | Promise<void>;
}) {
  const t = useTranslations("accounting.opening");
  const c = useTranslations("common");
  const undo = useActionForm(undoOpeningAction);
  // a closed reversal date: say what to do (reopen the month, or the year is final) instead of "choose a date"
  const refusal = undoRefusal(undo.result as never);

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const reason = String(new FormData(e.currentTarget).get("reason") ?? "");
    const res = await undo.submit({ companyId, reason });
    if (res?.ok) void onDone(res.data);
  }

  return (
    <Dialog open={open} onClose={onClose} title={t("undo")} closeLabel={c("back")}>
      {open ? (
        <Form onSubmit={onSubmit} native>
          <ErrorAlert testId={refusal ? "opening-undo-refused" : undefined} refusal={refusal ? null : undo.refusal}
            error={refusal ? refusal.kind === "yearClosed" ? t("undoYearClosed", { year: refusal.year }) : t("undoPeriodClosed", { year: refusal.year }) : undo.error}
            action={refusal && refusal.kind !== "yearClosed" ? <FixLink fix={{ id: "reopen" }} /> : undefined} />
          <Banner tone="warn">{previousYear ? t("undoWarningPrevious", { year: previousYear }) : t("undoWarning")}</Banner>
          <Field as="textarea" label={t("undoReason")} name="reason" required maxLength={500} hint={t("undoHint")}
            error={undo.fields.reason} />
          <div className="mz-row">
            <Button variant="danger" type="submit" disabled={undo.pending}>{t("undo")}</Button>
          </div>
        </Form>
      ) : null}
    </Dialog>
  );
}
