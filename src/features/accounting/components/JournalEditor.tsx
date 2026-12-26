"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { draftOf, nextVersion, recordedIn } from "@/lib/actions/recorded-read";
import type { ActionResult } from "@/lib/actions/result";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import Decimal from "decimal.js";
import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { ontoId, useNegativeCash } from "@/components/NegativeCash";
import { useId, useMemo, useRef, useState } from "react";
import type { ReactNode } from "react";
import { Amount } from "@/components/ui/Amount";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Field } from "@/components/ui/Field";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { useSettledChoice } from "@/lib/hooks/useSettledChoice";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { parseAmountInput, roundMoney } from "@/lib/money";
import type { AccountRow, JournalDetail, RateInfo } from "@/types/accounting";
import type { BranchRow } from "@/types/platform";
import { postJournalAction, saveJournalAction } from "../actions";
import { accountOptions } from "./account-options";
import { fmt, today } from "./format";
import { errorsByKey, sentKeys } from "./line-index";
import { ENGINE_ONLY_KEYS } from "./system-keys";
import { carryBranch } from "@/lib/branch/current-branch";
import { useNotify } from "@/lib/hooks/useNotify";
import { ErrorAlert } from "@/components/ui/Alert";
import { SavedByButtons } from "@/components/ui/Form";

type Line = { key: number; accountId: string; debit: string; credit: string; memo: string };
type Branch = Pick<BranchRow, "id" | "nameAr" | "nameEn">;

const blank = (key: number): Line => ({ key, accountId: "", debit: "", credit: "", memo: "" });

/**
 * Manual journal entry (accountant): lines with account, debit, credit and memo; running totals and the difference.
 * «رحّل القيد» stays disabled until debits equal credits (in SDG; a USD account's line is converted at today's rate for
 * this preview only — journal_post converts and enforces the balance itself).
 */
function JournalEditorBody({
  companyId,
  accounts,
  branches,
  rate,
  initial,
  defaultBranchId,
  onAnother,
}: {
  companyId: string;
  accounts: AccountRow[];
  branches: Branch[];
  rate: RateInfo | null;
  initial?: JournalDetail | null;
  /** R42: where a NEW entry's branch starts (documentBranchId: the shell's branch, else the main branch); a saved entry keeps its own */
  defaultBranchId?: string | null;
  onAnother: () => void;
}) {
  const t = useTranslations("accounting.journals");
  const te = useTranslations("errors");
  const types = useTranslations("accounting.type");
  const ui = useUiMessages();
  const locale = useLocale();
  const router = useRouter();
  const notify = useNotify();
  const ids = useId();
  const save = useActionForm(saveJournalAction);
  const cash = useNegativeCash();
  const post = useActionForm(cash.ask(postJournalAction, ontoId));
  const { message, fieldErrors } = useErrorMessages();

  const postable = useMemo(
    () => accounts.filter((a) => !a.isGroup && a.isActive && !ENGINE_ONLY_KEYS.has(a.systemKey ?? "")),
    [accounts],
  );
  const byId = useMemo(() => new Map(accounts.map((a) => [a.id, a])), [accounts]);
  // grouped by type; control accounts are listed but cannot be chosen (the server refuses them on a manual line)
  const accountChoices = useMemo(
    () => accountOptions(postable, { locale, typeName: (k) => types(k), disableControl: true, controlTag: t("controlTag"), showCurrency: true }),
    [postable, locale, types, t],
  );

  const [draftId, setDraftId] = useState<string | undefined>(initial?.id);
  /** the version of that draft this form holds: a colleague's change after it is refused and said */
  const version = useRef(initial?.updatedAt);
  // T002D: one key for a NEW entry, whatever is edited (a lost answer must not save it twice)
  const requestId = useDocumentRequestId();
  const created = useFormCreated();
  const [entryDate, setEntryDate] = useState(initial?.entryDate ?? today());
  // a new entry follows the shell's branch (Next keeps this page alive) until something is typed: settled below; a saved one keeps its own
  const branchOf = useSettledChoice(initial?.branchId ?? branches.find((b) => b.id === defaultBranchId)?.id ?? "");
  const branchId = branchOf.value;
  const [description, setDescription] = useState(initial?.description ?? "");
  const [lines, setLines] = useState<Line[]>(() => {
    const src = initial?.lines.length
      ? initial.lines.map((l, i) => ({ key: i, accountId: l.accountId, debit: l.debit, credit: l.credit, memo: l.memo ?? "" }))
      : [blank(0), blank(1)];
    return src;
  });
  const [nextKey, setNextKey] = useState(lines.length);

  // Running totals in SDG (preview).
  const totals = useMemo(() => {
    let debit = new Decimal(0);
    let credit = new Decimal(0);
    let complete = true;
    let count = 0;
    for (const l of lines) {
      const acc = byId.get(l.accountId);
      const factor = acc?.currency === "USD" ? (rate ? new Decimal(rate.rate) : null) : new Decimal(1);
      const d = l.debit ? parseAmountInput(l.debit) : null;
      const c = l.credit ? parseAmountInput(l.credit) : null;
      if ((l.debit && d === null) || (l.credit && c === null) || (d !== null && c !== null)) complete = false;
      if (d === null && c === null) {
        if (l.accountId) complete = false;
        continue;
      }
      if (!l.accountId || factor === null) complete = false;
      count++;
      if (d !== null) debit = debit.plus(roundMoney(new Decimal(d).times(factor ?? 1)));
      if (c !== null) credit = credit.plus(roundMoney(new Decimal(c).times(factor ?? 1)));
    }
    const difference = debit.minus(credit);
    return { debit, credit, difference, balanced: difference.isZero() && debit.gt(0) && complete && count >= 2 };
  }, [lines, byId, rate]);

  const readOnly = initial ? initial.status !== "draft" : false;
  const last = post.result ?? save.result;
  const serverError = post.pending || save.pending || requestId.earlier ? null : message(last);
  const fields = fieldErrors(last);

  function update(key: number, patch: Partial<Line>) {
    setLines((ls) => ls.map((l) => (l.key === key ? { ...l, ...patch } : l)));
  }
  // one stable account handler per line, so a line's picker (memo) does not redraw when another line changes
  const [accountSetters] = useState(() => new Map<number, (v: string) => void>());
  const setAccountOf = (key: number) => {
    let f = accountSetters.get(key);
    if (!f) {
      f = (v: string) => setLines((ls) => ls.map((l) => (l.key === key ? { ...l, accountId: v } : l)));
      accountSetters.set(key, f);
    }
    return f;
  };

  // the account handlers are kept across renders, so the branch settles on the content itself, in the render the edit causes
  if (branchOf.kept === null && (description !== "" || lines.some((l) => l.accountId || l.debit || l.credit || l.memo))) branchOf.settle();

  const isSent = (l: Line) => !!(l.accountId || l.debit || l.credit);
  // Which on-screen line each sent line is, frozen at submit (errors refer to the sent list).
  const [submittedKeys, setSubmittedKeys] = useState<number[]>([]);

  function payload() {
    setSubmittedKeys(sentKeys(lines, isSent, (l) => l.key));
    const sent = lines
      .filter(isSent)
      .map((l) => ({ accountId: l.accountId, debit: l.debit, credit: l.credit, memo: l.memo.trim() || undefined }));
    // asked for on every press: it also takes the last press's message away, so what this one is refused for is seen
    const key = requestId.get();
    return {
      companyId,
      id: draftId,
      version: draftId ? version.current : undefined,
      // only a new entry carries the key (a saved draft is updated by its id)
      requestId: draftId ? undefined : key,
      branchId,
      entryDate,
      description: description.trim() || undefined,
      lines: sent,
    };
  }

  /** An earlier press recorded something else. On «قيد جديد» the next press is an entry of its own; a saved entry's page shows it as it is now. */
  function recordedBefore(res: ActionResult<unknown> | undefined): boolean {
    version.current = nextVersion(res, draftId, version.current);
    const was = recordedIn(res);
    if (initial && was) router.refresh();
    if ((initial && was?.status !== "colleague") || !requestId.refused(res)) return false;
    setDraftId(draftOf(res)); // kept when a colleague changed it: the next press puts this content in its place
    return true;
  }

  async function onSave() {
    const res = await save.submit(payload());
    if (recordedBefore(res)) return;
    if (res?.ok) {
      const { id, status } = res.data as { id: string; status?: string };
      requestId.reset();
      if (!initial) created(); // a draft saved from «قيد جديد»: the next «قيد جديد» opens empty, not on this draft (T7-F)
      setDraftId(id);
      if (status !== "posted") notify.success(t("draftSaved")); // else an earlier press posted it: its page says so
      if (!initial) router.replace(carryBranch(`/${companyId}/accounting/journals/${id}`, window.location.search));
      else router.refresh();
    }
  }

  async function onPost() {
    const res = await post.submit(payload());
    if (res?.ok) {
      requestId.reset();
      if (!initial) created(); // posted from «قيد جديد»: never the same lines again under a new key (T7-F)
      const data = res.data as { id: string; number: string };
      notify.success(t("posted", { number: data.number }));
      router.push(carryBranch(`/${companyId}/accounting/journals/${data.id}`, window.location.search));
      router.refresh();
    } else if (res && !res.ok) {
      const d = draftOf(res);
      if (d) setDraftId(d);
      recordedBefore(res);
    }
  }

  const byKey = errorsByKey(fields, submittedKeys, { server: "line", client: "lines" });
  const lineError = (key: number, field: string) =>
    byKey[`${key}.${field}`] ?? (field === "amount" ? byKey[`${key}.debit`] ?? byKey[`${key}.credit`] : undefined);

  const branchName = (b: Branch) => (locale === "en" && b.nameEn ? b.nameEn : b.nameAr);
  const diffText = fmt(totals.difference.abs().toFixed(2));

  return (
    <SavedByButtons>
    <div className="mz-stack mz-stack--lg">
      {cash.dialog}
      <RecordedBefore answer={requestId.earlier} onNew={onAnother} use={initial ? <Button variant="ghost" onClick={onAnother}>{te("recorded.theirs")}</Button> : undefined} list={`/${companyId}/accounting/journals`} open={(id) => `/${companyId}/accounting/journals/${id}`} />
      <ErrorAlert error={serverError} />
      <Card>
        <div className="mz-filters">
          <Field label={t("date")} type="date" value={entryDate} onChange={(e) => setEntryDate(e.target.value)} required
            dir="ltr" disabled={readOnly} error={fields.entryDate} />
          <SearchSelect label={t("branch")} messages={ui.select} value={branchId} onChange={branchOf.choose} onSame={branchOf.choose} required
            disabled={readOnly} error={fields.branchId} options={branches.map((b) => ({ value: b.id, label: branchName(b) }))} />
          <Field label={t("description")} value={description} onChange={(e) => setDescription(e.target.value)} maxLength={500}
            disabled={readOnly} error={fields.description} />
        </div>
      </Card>

      <Card>
        <div className="mz-lines" role="group" aria-label={t("editTitle")}>
          {lines.map((l, i) => {
            const n = i + 1;
            return (
              <div key={l.key} className="mz-line" data-testid={`journal-line-${n}`}>
                <LineField short={t("account")} first={i === 0}>
                  <SearchSelect label={`${t("account")} — ${t("line", { n })}`} labelHidden messages={ui.select} placeholder={t("accountChoose")}
                    value={l.accountId} onChange={setAccountOf(l.key)} options={accountChoices} limit={400} disabled={readOnly}
                    error={lineError(l.key, "accountId") ?? lineError(l.key, "branchId")} />
                </LineField>
                <LineField id={`${ids}-d${l.key}`} label={`${t("debit")} — ${t("line", { n })}`} first={i === 0} short={t("debit")}
                  error={lineError(l.key, "debit") ?? lineError(l.key, "amount")}>
                  <input id={`${ids}-d${l.key}`} aria-label={`${t("debit")} — ${t("line", { n })}`} className="mz-field__input" inputMode="decimal" dir="ltr" autoComplete="off"
                    value={l.debit} disabled={readOnly} onChange={(e) => update(l.key, { debit: e.target.value })} />
                </LineField>
                <LineField id={`${ids}-c${l.key}`} label={`${t("credit")} — ${t("line", { n })}`} first={i === 0} short={t("credit")}
                  error={lineError(l.key, "credit")}>
                  <input id={`${ids}-c${l.key}`} aria-label={`${t("credit")} — ${t("line", { n })}`} className="mz-field__input" inputMode="decimal" dir="ltr" autoComplete="off"
                    value={l.credit} disabled={readOnly} onChange={(e) => update(l.key, { credit: e.target.value })} />
                </LineField>
                <LineField id={`${ids}-m${l.key}`} label={`${t("memo")} — ${t("line", { n })}`} first={i === 0} short={t("memo")}
                  error={lineError(l.key, "memo")}>
                  <input id={`${ids}-m${l.key}`} aria-label={`${t("memo")} — ${t("line", { n })}`} className="mz-field__input" value={l.memo} maxLength={500} disabled={readOnly}
                    onChange={(e) => update(l.key, { memo: e.target.value })} />
                </LineField>
                {readOnly ? <span /> : (
                  <div className="mz-line__remove">
                    <Button variant="ghost" disabled={lines.length <= 2} onClick={() => setLines((ls) => ls.filter((x) => x.key !== l.key))}>
                      <span aria-hidden="true">×</span>
                      <span className="mz-sr">{t("removeLine", { n })}</span>
                    </Button>
                  </div>
                )}
              </div>
            );
          })}
        </div>
        {!readOnly ? (
          <div className="mz-row" style={{ marginBlockStart: "var(--space-4)" }}>
            <Button onClick={() => { setLines((ls) => [...ls, blank(nextKey)]); setNextKey((k) => k + 1); }}>
              {t("addLine")}
            </Button>
          </div>
        ) : null}
      </Card>

      <div className="mz-sticky-bar">
        <div className="mz-sum">
          <div className="mz-sum__item">
            <span className="mz-sum__label">{t("debit")}</span>
            <Amount value={fmt(totals.debit.toFixed(2))} />
          </div>
          <div className="mz-sum__item">
            <span className="mz-sum__label">{t("credit")}</span>
            <Amount value={fmt(totals.credit.toFixed(2))} />
          </div>
          <div className="mz-sum__item">
            <span className="mz-sum__label">{t("difference")}</span>
            <span data-testid="journal-difference">
              <Amount value={diffText} />
            </span>
          </div>
          <p role="status" className={`mz-diff ${totals.balanced ? "mz-diff--ok" : totals.difference.isZero() ? "mz-diff--idle" : "mz-diff--bad"}`}>
            {totals.balanced ? t("balanced") : totals.difference.isZero() ? t("postDisabledHint") : t("unbalanced", { amount: `SDG ${diffText}` })}
          </p>
          {!readOnly ? (
            <div className="mz-row" style={{ marginInlineStart: "auto" }}>
              <Button data-saves onClick={onSave} disabled={save.pending || post.pending}>{t("saveDraft")}</Button>
              <Button variant="primary" data-saves onClick={onPost} disabled={!totals.balanced || save.pending || post.pending}
                aria-describedby={`${ids}-hint`}>
                {t("post")}
              </Button>
              <span id={`${ids}-hint`} className="mz-sr">{t("postDisabledHint")}</span>
            </div>
          ) : null}
        </div>
      </div>
    </div>
    </SavedByButtons>
  );
}

/**
 * One cell of a line: the column name is visible on a phone (and on the first desktop row), hidden otherwise; the
 * control itself carries the full name («الحساب — السطر 2») in aria-label.
 */
function LineField({ id, short, first, error, children }: {
  /** The control's id. Left out for a control that labels itself (SearchSelect): the column name is then only shown, not linked. */
  id?: string; label?: string; short: string; first: boolean; error?: string; children: ReactNode;
}) {
  const cls = `mz-field__label mz-line__label${first ? " is-first" : ""}`;
  return (
    <div className={`mz-field${error ? " mz-field--error" : ""}`}>
      {id ? <label htmlFor={id} className={cls}>{short}</label> : <span className={cls} aria-hidden="true">{short}</span>}
      {children}
      {error ? <span className="mz-field__hint" role="alert">{error}</span> : null}
    </div>
  );
}

/** JournalEditor that opens empty on the next visit after a successful create (FreshForm, T007 T7-F). A saved draft being edited, or a refused save or post, keeps the entry as it is. */
export function JournalEditor(props: Omit<Parameters<typeof JournalEditorBody>[0], "onAnother">) {
  const [again, setAgain] = useState(0);
  return <FreshForm key={again}><JournalEditorBody {...props} onAnother={() => setAgain((n) => n + 1)} /></FreshForm>;
}
