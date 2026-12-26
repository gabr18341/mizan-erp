"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { useLocale, useTranslations } from "next-intl";
import { useState } from "react";
import { Alert, ErrorAlert, PageState } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FileInput } from "@/components/ui/FileInput";
import { Actions, Stack } from "@/components/ui/layout";
import { List, ListItem } from "@/components/ui/List";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Text } from "@/components/ui/text";
import { readImportFile } from "@/features/inventory/components/import-parser";
import { checkImportFile } from "@/features/inventory/components/import-file";
import { day } from "@/features/sales/components/format";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { ActionResult } from "@/lib/actions/result";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { applyEmployeesImportAction, importAttendanceAction, validateEmployeesImportAction } from "../actions";
import { HR_COLUMNS, HR_MAX_ROWS, expiredIdentities, hrRows, hrTemplate } from "../hr-import-model";
import type { ExpiredIdentity, HrImportKind, HrProblem, HrRow } from "../hr-import-model";
import { hrErrorsOf } from "./hr-errors";

type Loaded = { fileName: string; rows: HrRow[]; lines: number[] };
/** expired: the documents of passing rows that have expired (M4: imported all the same, as the employee's card stores them with a warning). */
type Checked = { valid: boolean; rowErrors: Record<number, string>; truncated?: boolean; expired?: ExpiredIdentity[] };

/**
 * The HR imports (carry 8): employees (import_employees_validate, then apply once for that content: one request id, a second press
 * replays) and an attendance file of a fingerprint device or a sheet (attendance_import: the codes resolved by the server, 3000 rows at
 * most, atomic: the whole file or nothing). The file is read in the browser (xlsx or csv); each refused row is marked with its reason.
 */
export function HrImport({ companyId, kind, listHref }: { companyId: string; kind: HrImportKind; listHref: string }) {
  const t = useTranslations("hr.import");
  const th = useTranslations("hr.errors");
  const te = useTranslations("errors");
  const ui = useUiMessages();
  const lang: "ar" | "en" = useLocale() === "en" ? "en" : "ar";
  /** one id until an answer settles it, whatever file is read meanwhile: a corrected file after a lost answer must not add everyone again */
  const ids = useDocumentRequestId();
  const [loaded, setLoaded] = useState<Loaded | null>(null);
  const [problems, setProblems] = useState<string[]>([]);
  const [checked, setChecked] = useState<Checked | null>(null);
  const [busy, setBusy] = useState<"read" | "check" | "apply" | null>(null);
  const [error, setError] = useErrorState<{ text: string; refusal?: ActionResult<unknown> } | null>(null);
  const [done, setDone] = useState<string | null>(null);
  const notify = useNotify();
  const header = (key: string) => HR_COLUMNS[kind].find(([k]) => k === key)?.[lang === "ar" ? 1 : 2] ?? key;

  function reset() { setLoaded(null); setProblems([]); setChecked(null); setError(null); setDone(null); }
  function problemText(p: HrProblem): string {
    switch (p.code) {
      case "empty_file": return t("problem.empty");
      case "missing_column": return t("problem.missing", { column: header(p.column) });
      case "unknown_column": return t("problem.unknown", { column: p.column });
      case "duplicate_column": return t("problem.duplicate", { column: header(p.column) });
      case "too_many_rows": return t("problem.tooMany", { max: p.max });
    }
  }
  /** A refusal: row errors marked on their rows, else one sentence (too many rows, a right, the rate limit). */
  function refused(res: Exclude<ActionResult<unknown>, { ok: true }>) {
    const e = hrErrorsOf(th, te, res);
    if (Object.keys(e.rows).length > 0) {
      setChecked({ valid: false, rowErrors: e.rows });
      setError({ text: t("hasErrors", { count: Object.keys(e.rows).length }) });
    } else setError({ text: e.form ?? te("UNKNOWN"), refusal: res });
  }

  async function onFile(file: File) {
    reset();
    const bad = checkImportFile(file);
    if (bad) { setProblems([bad.code === "too_large" ? t("problem.tooLarge", { max: bad.max }) : bad.code === "wrong_type" ? t("problem.wrongType") : t("problem.empty")]); return; }
    setBusy("read");
    try {
      const parsed = hrRows(kind, await readImportFile(file));
      setProblems(parsed.problems.map(problemText));
      if (parsed.problems.some((p) => p.code !== "unknown_column") || parsed.rows.length === 0) { if (!parsed.rows.length && !parsed.problems.length) setProblems([t("problem.empty")]); return; }
      const next = { fileName: file.name, rows: parsed.rows, lines: parsed.lines };
      setLoaded(next);
      if (kind === "attendance") { setChecked({ valid: true, rowErrors: {} }); return; }
      setBusy("check");
      const res = await validateEmployeesImportAction({ companyId, rows: next.rows }).catch(() => undefined);
      if (!res) setError({ text: te("network") });
      else if (res.ok) {
        const d = res.data as { valid?: boolean; errors?: { row: number; field: string; code: string }[]; truncated?: boolean; warnings?: unknown };
        const rowErrors = hrErrorsOf(th, te, { ok: false, code: "VALIDATION_FAILED", detail: { errors: d.errors ?? [] } }).rows;
        setChecked({ valid: !!d.valid, rowErrors, truncated: d.truncated, expired: expiredIdentities(d.warnings) });
      } else refused(res);
    } catch {
      setProblems([t("unreadable")]);
    } finally {
      setBusy(null);
    }
  }
  async function apply() {
    if (!loaded || !checked?.valid || busy) return;
    setBusy("apply");
    setError(null);
    let stale = false;
    const res = kind === "employees"
      ? await applyEmployeesImportAction({ companyId, rows: loaded.rows, fileName: loaded.fileName, requestId: ids.get() })
        .catch((e: unknown) => { stale = isStaleActionError(e); return undefined; })
      : await importAttendanceAction({ companyId, rows: loaded.rows, fileName: loaded.fileName }).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
    setBusy(null);
    if (res?.ok) {
      const d = (res.data ?? {}) as Record<string, unknown>;
      const made = kind === "employees" ? t("done.employees", { count: Number(d.employees ?? 0), salaries: Number(d.salaries ?? 0), identities: Number(d.identities ?? 0) })
        : t("done.attendance", { created: Number(d.created ?? 0), updated: Number(d.updated ?? 0), cleared: Number(d.cleared ?? 0) });
      setDone(made);
      notify.success(made);
      ids.reset();
      return;
    }
    if (ids.refused(res)) return;
    if (res) refused(res);
    else setError({ text: te(stale ? "staleVersion" : "network") });
  }
  function template() {
    const url = URL.createObjectURL(new Blob([hrTemplate(kind, lang)], { type: "text/csv;charset=utf-8" }));
    const a = document.createElement("a");
    a.href = url;
    a.download = `${t(`fileName.${kind}`)}.csv`;
    a.click();
    URL.revokeObjectURL(url);
  }

  if (done) {
    return (
      <Card>
        <Stack>
          <Text testId="import-done">{done}</Text>
          <Actions><Button variant="primary" href={listHref}>{t(`toList.${kind}`)}</Button><Button onClick={reset}>{t("another")}</Button></Actions>
        </Stack>
      </Card>
    );
  }
  const clean = !!checked?.valid && Object.keys(checked.rowErrors).length === 0;
  const shown = kind === "employees" ? ["full_name", "branch", "hired_on", "basic_salary"] : ["employee_code", "day", "status", "late_minutes"];
  return (
    <Stack gap="lg">
      <Card>
        <Stack>
          <Text>{t(`intro.${kind}`, { max: HR_MAX_ROWS[kind] })}</Text>
          <Actions><Button onClick={template}>{t("template")}</Button></Actions>
          <FileInput messages={ui.file} label={t("file")} buttonLabel={t("choose")} accept=".xlsx,.csv" acceptHint={t("fileHint")} loadingHint={t("loading")}
            statusTestId="import-file-name" disabled={busy !== null} onFile={(f) => void onFile(f)} statusText={loaded ? loaded.fileName : ""} />
          {busy === "read" || busy === "check" ? <Text variant="meta">{t("checking")}</Text> : null}
          {problems.length ? <PageState tone="error"><List>{problems.map((p, i) => <ListItem key={i}>{p}</ListItem>)}</List></PageState> : null}
          <RecordedBefore answer={ids.earlier} list={listHref} />
          <ErrorAlert error={error?.text} refusal={error?.refusal} testId="import-error" />
        </Stack>
      </Card>
      {loaded && checked ? (
        <Card>
          <Stack>
            {clean ? <Alert tone="info">{t("clean", { count: loaded.rows.length })}</Alert> : null}
            {checked.truncated ? <Alert tone="info">{t("truncated")}</Alert> : null}
            {clean && checked.expired?.length ? (
              <Alert tone="warning">
                <span data-testid="import-expired">{t("expired", { count: checked.expired.length })}</span>
                <List>{checked.expired.map((x) => <ListItem key={x.row}>{t("expiredRow", { line: loaded.lines[x.row - 1] ?? x.row, date: day(x.idExpiry) })}</ListItem>)}</List>
              </Alert>
            ) : null}
            <DataTable label={t("rows")} rows={loaded.rows.map((r, i) => ({ r, n: i + 1 }))} rowKey={(x) => String(x.n)}
              rowAttrs={(x) => ({ "data-testid": `import-row-${x.n}`, "data-bad": checked.rowErrors[x.n] ? "true" : "false" })}
              rowState={(x) => (checked.rowErrors[x.n] ? "bad" : undefined)} columns={[
                { key: "line", header: t("line"), cell: (x) => loaded.lines[x.n - 1] ?? x.n },
                ...shown.map((k) => ({ key: k, header: header(k), cell: (x: { r: HrRow }) => (x.r[k] ? <bdi>{x.r[k]}</bdi> : "—") })),
                { key: "status_", header: t("state"), cell: (x) => (checked.rowErrors[x.n] ? <Text variant="meta">{checked.rowErrors[x.n]}</Text>
                  : <StatusBadge tone="posted">{t("ok")}</StatusBadge>) },
              ]} />
            <Actions>
              <Button variant="primary" disabled={!clean || busy !== null} pending={busy === "apply"} onClick={() => void apply()} data-testid="import-apply">{t(`apply.${kind}`)}</Button>
              <Button onClick={reset} disabled={busy !== null}>{t("cancel")}</Button>
            </Actions>
            {kind === "attendance" ? <Text variant="meta">{t("atomic")}</Text> : null}
          </Stack>
        </Card>
      ) : null}
    </Stack>
  );
}
