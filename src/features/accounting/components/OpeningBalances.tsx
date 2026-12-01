"use client";

import { useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useId, useState } from "react";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Dialog } from "@/components/ui/Dialog";
import { Field } from "@/components/ui/Field";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { applyOpeningAction, validateOpeningAction } from "../actions";
import { keyOfSent, sentKeys } from "./line-index";
import { parseOpeningText } from "./opening-text";
import { fmt } from "./format";
import { OpeningWarning } from "./OpeningWarning";

type Row = { key: number; accountCode: string; branch: string; debit: string; credit: string };
const blank = (key: number): Row => ({ key, accountCode: "", branch: "", debit: "", credit: "" });
type RowError = { row: number; field: string; code: string };

/**
 * Opening balances (accountant): type or paste rows (account code, branch code, debit, credit); «افحص» runs
 * opening_balances_validate and lists row errors and the difference that goes to 3214; «طبّق» posts the one entry.
 */
export function OpeningBalances({ companyId, blockedCodes = [] }: {
  companyId: string;
  /** Codes the RPC refuses as opening rows (3213, 3214, 1155): flagged before sending; the RPC still decides. */
  blockedCodes?: string[];
}) {
  const t = useTranslations("accounting.opening");
  const tf = useTranslations("errors.field");
  const c = useTranslations("common");
  const ids = useId();
  const router = useRouter();
  const check = useActionForm(validateOpeningAction);
  const apply = useActionForm(applyOpeningAction);
  const { message } = useErrorMessages();
  const [rows, setRows] = useState<Row[]>([blank(0), blank(1)]);
  const [nextKey, setNextKey] = useState(2);
  const [paste, setPaste] = useState("");
  const [confirming, setConfirming] = useState(false);
  const [localErrors, setLocalErrors] = useState<RowError[]>([]);

  /** Row errors the browser can see without asking (system accounts); 1-based over the sent rows, like the RPC's. */
  function precheck(): boolean {
    const sent = rows.filter(isSent);
    const errs = sent.flatMap((r, i) =>
      blockedCodes.includes(r.accountCode.trim()) ? [{ row: i + 1, field: "account", code: "not_allowed" }] : []);
    setSubmittedKeys(sentKeys(rows, isSent, (r) => r.key));
    setLocalErrors(errs);
    return errs.length === 0;
  }

  const isSent = (r: Row) => !!(r.accountCode || r.debit || r.credit);
  // Which on-screen row each sent row is, frozen at submit (server {row: n} and zod "rows.i" refer to the sent list).
  const [submittedKeys, setSubmittedKeys] = useState<number[]>([]);
  const input = () => {
    setSubmittedKeys(sentKeys(rows, isSent, (r) => r.key));
    return inputRows();
  };
  const inputRows = () => ({
    companyId,
    rows: rows
      .filter(isSent)
      .map((r) => ({ accountCode: r.accountCode.trim(), branch: r.branch.trim() || undefined, debit: r.debit, credit: r.credit })),
  });

  const checked = !localErrors.length && check.result?.ok ? (check.result.data as {
    valid: boolean; errors: RowError[]; difference?: number; already_applied?: boolean; warnings?: { code: string }[];
  }) : null;
  const applied = apply.result?.ok ? (apply.result.data as { number: string; warnings?: { code: string }[] }) : null;
  const rowErrors: RowError[] = localErrors.length ? localErrors : checked?.errors ?? ((apply.result && !apply.result.ok
    ? (apply.result.detail as { errors?: RowError[] } | undefined)?.errors?.filter((e) => e.row !== undefined) : undefined) ?? []);
  const errText = (e: RowError) => (tf.has(e.code) ? tf(e.code) : tf("invalid"));
  const update = (key: number, patch: Partial<Row>) => setRows((rs) => rs.map((r) => (r.key === key ? { ...r, ...patch } : r)));
  // Client-side zod errors index sent rows from 0 ("rows.0.debit"); server errors from 1 ({row: 1}); both map to the UI row.
  const clientErr = (key: number) => {
    const r = apply.result && !apply.result.ok ? apply.result : check.result;
    if (!r || r.ok) return undefined;
    const errs = (r.detail as { errors?: { field: string }[] } | undefined)?.errors ?? [];
    return errs.some((e) => {
      const m = /^rows\.(\d+)\./.exec(e.field);
      return m !== null && keyOfSent(submittedKeys, Number(m[1]), 0) === key;
    }) ? tf("invalid") : undefined;
  };
  const uiRow = (sentRow: number) => {
    const key = keyOfSent(submittedKeys, sentRow, 1);
    return key === undefined ? sentRow : rows.findIndex((r) => r.key === key) + 1;
  };

  const serverError = check.pending || apply.pending ? null : message(apply.result ?? check.result);

  return (
    <div className="mz-stack mz-stack--lg">
      <p className="mz-body">{t("intro")}</p>
      {serverError ? <Banner tone="error">{serverError}</Banner> : null}
      {applied ? <Banner tone="info">{t("applied", { number: applied.number })}</Banner> : null}
      {applied ? <OpeningWarning companyId={companyId} warnings={applied.warnings as never} /> : null}
      {checked?.already_applied ? <Banner tone="warn">{t("alreadyApplied")}</Banner> : null}
      {checked && checked.valid ? (
        <Banner tone="info">{t("valid", { difference: `SDG ${fmt(String(checked.difference ?? 0))}` })}</Banner>
      ) : null}
      {checked && checked.valid ? <OpeningWarning companyId={companyId} warnings={checked.warnings as never} /> : null}
      {rowErrors.length ? (
        <Banner tone="error">
          <ul className="mz-list" style={{ gap: 0 }}>
            {rowErrors.map((e, i) => (
              <li key={i} style={{ padding: 0, border: 0 }}>{t("rowError", { n: uiRow(e.row), message: errText(e) })}</li>
            ))}
          </ul>
        </Banner>
      ) : null}

      <Card>
        <div className="mz-stack">
          <Field as="textarea" label={t("paste")} hint={t("pasteHint")} value={paste} dir="ltr" onChange={(e) => setPaste(e.target.value)} />
          <div className="mz-row">
            <Button disabled={!paste.trim()} onClick={() => {
              const parsed = parseOpeningText(paste);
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
                const bad = rowErrors.some((e) => keyOfSent(submittedKeys, e.row, 1) === r.key) || !!clientErr(r.key);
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
                          aria-invalid={bad ? true : undefined}
                          value={r[f]} onChange={(e) => update(r.key, { [f]: e.target.value })} style={{ minWidth: 110 }} />
                      </td>
                    ))}
                    <td>
                      <Button variant="ghost" disabled={rows.length <= 1} onClick={() => setRows((rs) => rs.filter((x) => x.key !== r.key))}>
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
          <Button onClick={() => { setRows((rs) => [...rs, blank(nextKey)]); setNextKey((k) => k + 1); }}>{t("addRow")}</Button>
        </div>
      </Card>

      <div className="mz-row">
        <Button disabled={check.pending} onClick={() => { if (precheck()) check.submit(input()); }}>{t("check")}</Button>
        <Button variant="primary" disabled={!checked?.valid || checked.already_applied || apply.pending}
          onClick={() => setConfirming(true)}>
          {t("apply")}
        </Button>
      </div>

      <Dialog open={confirming} onClose={() => setConfirming(false)} title={t("apply")} closeLabel={c("back")}>
        <div className="mz-stack">
          <p className="mz-body">{t("applyConfirm")}</p>
          <div className="mz-row">
            <Button variant="primary" disabled={apply.pending} onClick={async () => {
              if (!precheck()) { setConfirming(false); return; }
              const res = await apply.submit(input());
              setConfirming(false);
              if (res?.ok) router.refresh();
            }}>{t("apply")}</Button>
          </div>
        </div>
      </Dialog>
    </div>
  );
}
