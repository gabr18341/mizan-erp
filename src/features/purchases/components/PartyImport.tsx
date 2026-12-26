"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { useLocale, useTranslations } from "next-intl";
import { useState } from "react";
import { Alert, ErrorAlert, PageState } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { List, ListItem } from "@/components/ui/List";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { FileInput } from "@/components/ui/FileInput";
import { Actions, Stack } from "@/components/ui/layout";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { Text } from "@/components/ui/text";
import { readImportFile } from "@/features/inventory/components/import-parser";
import { checkImportFile } from "@/features/inventory/components/import-file";
import { fieldMessage } from "@/lib/actions/error-message";
import { isStaleActionError } from "@/lib/actions/stale-action";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { ActionResult } from "@/lib/actions/result";
import { useNotify } from "@/lib/hooks/useNotify";
import { useErrorState } from "@/lib/hooks/useErrorState";
import { applyPartyImportAction, validatePartyImportAction } from "../actions";
import { PARTY_COLUMNS, PARTY_MAX_OPENINGS, PARTY_MAX_ROWS, applyRowErrors, partyImportWarnings, partyRows, partyTemplate, shownWarningRows, unsendableNumbers } from "../party-import-model";
import type { PartyImportWarning, PartyKind, PartyProblem, PartyRow } from "../party-import-model";

type RowError = { row: number; field: string; code: string; max?: number };
type Validation = { valid: boolean; errors: RowError[]; truncated: boolean; rows: number; openings: number; warnings?: unknown } & Record<string, unknown>;
type Loaded = { fileName: string; rows: PartyRow[]; lines: number[] };

/**
 * The suppliers or customers import (PRD 01 §10, carry 2): the file is read in the browser (xlsx or csv), checked by the server row by row
 * (import_*_validate), and applied once for that content (one request id; a second press replays). A file with opening balances needs
 * accounting.opening and at most 500 such rows (too_many_openings {max}): both are said plainly. Nothing is half-applied: the server takes
 * the whole file or none of it.
 */
export function PartyImport({ companyId, kind, listHref }: { companyId: string; kind: PartyKind; listHref: string }) {
  const t = useTranslations("purchases.import");
  const te = useTranslations("errors");
  const tp = useTranslations("purchases.errors");
  const ui = useUiMessages();
  const lang: "ar" | "en" = useLocale() === "en" ? "en" : "ar";
  /** one id until an answer settles it, whatever file is read meanwhile: a corrected file after a lost answer must not add everyone again */
  const ids = useDocumentRequestId();
  const [loaded, setLoaded] = useState<Loaded | null>(null);
  const [problems, setProblems] = useState<string[]>([]);
  const [validation, setValidation] = useState<Validation | null>(null);
  const [busy, setBusy] = useState<"read" | "check" | "apply" | null>(null);
  const [error, setError] = useErrorState<string | null>(null);
  const notify = useNotify();
  const [done, setDone] = useState<{ count: number; openings: number } | null>(null);
  const header = (key: string) => PARTY_COLUMNS[kind].find(([k]) => k === key)?.[lang === "ar" ? 1 : 2] ?? key;

  function reset() { setLoaded(null); setProblems([]); setValidation(null); setError(null); setDone(null); }
  function problemText(p: PartyProblem): string {
    switch (p.code) {
      case "empty_file": return t("problem.empty");
      case "missing_column": return t("problem.missing", { column: header(p.column) });
      case "unknown_column": return t("problem.unknown", { column: p.column });
      case "duplicate_column": return t("problem.duplicate", { column: header(p.column) });
      case "too_many_rows": return t("problem.tooMany", { max: p.max });
    }
  }
  /** A refusal of the whole file: too many rows or openings, or the opening right (accounting.opening). */
  function fileRefusal(res: Exclude<ActionResult<unknown>, { ok: true }>): string {
    const errs = ((res.detail as { errors?: RowError[] } | undefined)?.errors ?? []).filter((e) => e.field === "rows");
    if (res.code === "VALIDATION_FAILED" && errs.length) return errs.map((e) => (e.code === "too_many_openings" ? t("tooManyOpenings", { max: e.max ?? PARTY_MAX_OPENINGS }) : t("problem.tooMany", { max: e.max ?? PARTY_MAX_ROWS[kind] }))).join(" · ");
    if (res.code === "INSUFFICIENT_PERMISSION" && (res.detail as { permission?: string } | undefined)?.permission === "accounting.opening") return t("openingWho");
    return tp.has(`code.${res.code}`) ? tp(`code.${res.code}`) : te(res.code);
  }
  const rowText = (e: RowError) => `${header(e.field)}: ${t.has(`code.${e.code}`) ? t(`code.${e.code}`, { max: e.max ?? 0 }) : fieldMessage(te, `import.${e.field}`, e.code, { max: e.max ?? 0 })}`;
  // M5 + M6: a tax number or registration held by a party of this kind the importer can see (named), or by an earlier row - imported
  // all the same, said on its row (the earlier row as the file's line, the number the table shows)
  const warnText = (w: PartyImportWarning) => `${header(w.field)}: ${"earlierRow" in w ? t("warnEarlier", { line: loaded?.lines[w.earlierRow - 1] ?? w.earlierRow })
    : w.holder.others ? t(`warnHeldOthers.${kind}`, { name: w.holder.name, code: w.holder.code, count: w.holder.others })
    : t(`warnHeld.${kind}`, { name: w.holder.name, code: w.holder.code })}`;

  async function onFile(file: File) {
    reset();
    const bad = checkImportFile(file);
    if (bad) { setProblems([bad.code === "too_large" ? t("problem.tooLarge", { max: bad.max }) : bad.code === "wrong_type" ? t("problem.wrongType") : t("problem.empty")]); return; }
    setBusy("read");
    try {
      const parsed = partyRows(kind, await readImportFile(file));
      const blocking = parsed.problems.filter((p) => p.code !== "unknown_column");
      setProblems(parsed.problems.map(problemText));
      if (blocking.length || parsed.rows.length === 0) { if (!parsed.rows.length && !parsed.problems.length) setProblems([t("problem.empty")]); return; }
      const next = { fileName: file.name, rows: parsed.rows, lines: parsed.lines };
      setLoaded(next);
      setBusy("check");
      const res = await validatePartyImportAction({ companyId, kind, rows: next.rows }).catch(() => undefined);
      if (!res) setError(te("network"));
      else if (res.ok) setValidation(res.data as unknown as Validation);
      else setError(fileRefusal(res));
    } catch {
      setProblems([t("unreadable")]);
    } finally {
      setBusy(null);
    }
  }
  async function apply() {
    if (!loaded || !validation?.valid || busy) return;
    setBusy("apply");
    setError(null);
    let stale = false;
    const res = await applyPartyImportAction({ companyId, kind, rows: loaded.rows, fileName: loaded.fileName, requestId: ids.get() })
      .catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
    setBusy(null);
    if (res?.ok) {
      const d = res.data as Record<string, unknown>;
      const made = { count: Number(d[kind] ?? 0), openings: Number(d.openings ?? 0) };
      setDone(made);
      notify.success(t(`done.${kind}`, made));
      ids.reset();
      return;
    }
    if (ids.refused(res)) return;
    // a row refused at apply (M-6): marked on its row as at validation, the file must be corrected first
    const rows = res ? applyRowErrors(res) : [];
    if (rows.length && validation) {
      setValidation({ ...validation, valid: false, errors: rows });
      setError(t("applyRows"));
      return;
    }
    setError(res ? fileRefusal(res) : te(stale ? "staleVersion" : "network"));
  }
  function template() {
    const url = URL.createObjectURL(new Blob([partyTemplate(kind, lang)], { type: "text/csv;charset=utf-8" }));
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
          <Text testId="import-done">{t(`done.${kind}`, { count: done.count, openings: done.openings })}</Text>
          <Actions><Button variant="primary" href={listHref}>{t(`toList.${kind}`)}</Button><Button onClick={reset}>{t("another")}</Button></Actions>
        </Stack>
      </Card>
    );
  }
  const errorsByRow = new Map<number, RowError[]>();
  for (const e of validation?.errors ?? []) errorsByRow.set(e.row, [...(errorsByRow.get(e.row) ?? []), e]);
  const clean = !!validation?.valid && validation.errors.length === 0;
  // M5 + M6: duplicate tax numbers / registrations of either kind (never a refusal: the file stays valid), by row
  const warnings = partyImportWarnings(validation?.warnings);
  const unsendable = kind === "customers" && loaded ? unsendableNumbers(loaded.rows) : new Map<number, "whatsapp" | "phone">();
  const unsendableRows = shownWarningRows(unsendable, new Set(errorsByRow.keys()));
  const warnedRows = shownWarningRows(warnings, new Set(errorsByRow.keys()));   // a row with an error shows its errors only
  return (
    <Stack gap="lg">
      <Card>
        <Stack>
          <Text>{t(`intro.${kind}`, { max: PARTY_MAX_ROWS[kind], openings: PARTY_MAX_OPENINGS })}</Text>
          <Actions><Button onClick={template}>{t("template")}</Button></Actions>
          <FileInput messages={ui.file} label={t("file")} buttonLabel={t("choose")} accept=".xlsx,.csv" acceptHint={t("fileHint")} loadingHint={t("loading")}
            statusTestId="import-file-name" disabled={busy !== null} onFile={(f) => void onFile(f)} statusText={loaded ? loaded.fileName : ""} />
          {busy === "read" || busy === "check" ? <Text variant="meta">{t("checking")}</Text> : null}
          {problems.length ? <PageState tone="error"><List>{problems.map((p, i) => <ListItem key={i}>{p}</ListItem>)}</List></PageState> : null}
          <RecordedBefore answer={ids.earlier} list={listHref} />
          <ErrorAlert error={error} testId="import-error" />
        </Stack>
      </Card>
      {loaded && validation ? (
        <Card>
          <Stack>
            {clean ? <Alert tone="info">{t("clean", { rows: validation.rows, openings: validation.openings })}</Alert>
              : <PageState tone="error">{t("hasErrors", { count: errorsByRow.size })}</PageState>}
            {validation.truncated ? <Alert tone="info">{t("truncated")}</Alert> : null}
            {warnedRows > 0 ? <Alert tone="warning"><span data-testid="import-warnings">{t("warnings", { count: warnedRows })}</span></Alert> : null}
            {unsendableRows > 0 ? <Alert tone="warning"><span data-testid="import-unsendable">{t("unsendable", { count: unsendableRows })}</span></Alert> : null}
            <DataTable label={t("rows")} rows={loaded.rows.map((r, i) => ({ r, n: i + 1 }))} rowKey={(x) => String(x.n)}
              rowAttrs={(x) => ({ "data-testid": `import-row-${x.n}`, "data-bad": errorsByRow.has(x.n) ? "true" : "false" })} rowState={(x) => (errorsByRow.has(x.n) ? "bad" : undefined)} columns={[
                { key: "line", header: t("line"), cell: (x) => loaded.lines[x.n - 1] ?? x.n },
                { key: "name", header: header("name"), kind: "name", cell: (x) => <bdi>{x.r.name ?? "—"}</bdi> },
                { key: "phone", header: header("phone"), cell: (x) => (x.r.phone ? <bdi dir="ltr">{x.r.phone}</bdi> : "—") },
                { key: "opening", header: header("opening_balance"), kind: "num", cell: (x) => (x.r.opening_balance ? <bdi dir="ltr">{x.r.opening_balance}</bdi> : "—") },
                { key: "status", header: t("status"), cell: (x) => (errorsByRow.has(x.n)
                  ? <List>{errorsByRow.get(x.n)!.map((e, k) => <ListItem key={k}>{rowText(e)}</ListItem>)}</List>
                  : warnings.has(x.n) || unsendable.has(x.n) ? (
                    <Stack>
                      <StatusBadge tone="posted">{t("ok")}</StatusBadge>
                      <List>
                        {(warnings.get(x.n) ?? []).map((w, k) => <ListItem key={k}>{warnText(w)}</ListItem>)}
                        {unsendable.has(x.n) ? <ListItem key="wa">{`${header(unsendable.get(x.n)!)}: ${t("unsendableNumber")}`}</ListItem> : null}
                      </List>
                    </Stack>
                  ) : <StatusBadge tone="posted">{t("ok")}</StatusBadge>) },
              ]} />
            <Actions>
              <Button variant="primary" disabled={!clean || busy !== null} pending={busy === "apply"} onClick={() => void apply()}>{t(`apply.${kind}`)}</Button>
              <Button onClick={reset} disabled={busy !== null}>{t("cancel")}</Button>
            </Actions>
            {!clean ? <Text variant="meta">{t("applyBlocked")}</Text> : null}
          </Stack>
        </Card>
      ) : null}
    </Stack>
  );
}
