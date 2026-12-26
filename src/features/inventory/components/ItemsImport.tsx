"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { useLocale, useTranslations } from "next-intl";
import { useState, useSyncExternalStore } from "react";
import type { ChangeEvent } from "react";
import { useDocumentRequestId } from "@/lib/hooks/useRequestId";
import { FixLink } from "@/components/ui/FixLink";
import { Banner } from "@/components/ui/Banner";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { fieldMessage } from "@/lib/actions/error-message";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import type { ImportRowError, ImportValidation } from "@/types/inventory";
import { importItemsAction, validateImportAction } from "../actions";
import { HEADERS, IMPORT_KEYS } from "./import-columns";
import { checkImportFile } from "./import-file";
import type { FileProblem } from "./import-file";
import type { ImportRow } from "./import-columns";
import { IMPORT_MAX_ROWS, buildTemplateCsv, fileLineOfRow, readImportFile, tableToRows } from "./import-parser";
import type { TableProblem } from "./import-parser";
import { fmtNum } from "./format";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";
import { useNotify } from "@/lib/hooks/useNotify";
import { ErrorAlert, PageState } from "@/components/ui/Alert";
import { useErrorState } from "@/lib/hooks/useErrorState";

type Loaded = { fileName: string; rows: ImportRow[]; lines: number[] };
type Done = { items: number; categories: number; units: number; barcodes: number; prices: number };

/** Design preview only: a file already read and its server answer, so the screen can be drawn without a server. */
export type ImportPreview = { fileName: string; rows: ImportRow[]; lines: number[]; validation: ImportValidation; done?: Done };

const KEYS = new Set<string>(IMPORT_KEYS);

/**
 * Items import. The file is read in the browser (xlsx or csv) into the rows import_items_validate takes; the server's answer is
 * shown row by row; "apply" stays disabled until the validation is clean, and the apply sends one request id for that content.
 * Nothing is split into chunks: the server accepts a whole file or none of it.
 */
export function ItemsImport({ companyId, canManage, preview }: { companyId: string; canManage: boolean; preview?: ImportPreview }) {
  const keepBranch = useKeepBranch();
  const t = useTranslations("inventory.import");
  const notify = useNotify();
  const te = useTranslations("errors");
  const c = useTranslations("common");
  const locale = useLocale();
  const lang: "ar" | "en" = locale === "en" ? "en" : "ar";
  const { message, network } = useErrorMessages();
  const validate = useActionForm(validateImportAction);
  const apply = useActionForm(importItemsAction);
  /** one id until an answer settles it, whatever file is read meanwhile */
  const ids = useDocumentRequestId();

  const [loaded, setLoaded] = useState<Loaded | null>(preview ? { fileName: preview.fileName, rows: preview.rows, lines: preview.lines } : null);
  const [problems, setProblems] = useState<TableProblem[]>([]);
  const [readError, setReadError] = useErrorState<string | null>(null);
  const [validation, setValidation] = useState<ImportValidation | null>(preview?.validation ?? null);
  const [capErrors, setCapErrors] = useState<ImportRowError[]>([]);
  const [validateError, setValidateError] = useErrorState<string | null>(null);
  const [done, setDone] = useState<Done | null>(preview?.done ?? null);
  const [reading, setReading] = useState(false);
  const [picked, setPicked] = useState<string | null>(preview?.fileName ?? null);
  const [fileProblem, setFileProblem] = useState<FileProblem | null>(null);
  // The file box stays disabled until the page is interactive: a file chosen before hydration would be dropped without a word.
  const ready = useSyncExternalStore(() => () => {}, () => true, () => false);

  function reset() {
    setLoaded(null); setProblems([]); setReadError(null); setValidation(null); setCapErrors([]); setValidateError(null); setDone(null); setFileProblem(null);
  }

  function downloadTemplate() {
    const blob = new Blob([buildTemplateCsv(lang)], { type: "text/csv;charset=utf-8" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = lang === "ar" ? "قالب-استيراد-الأصناف.csv" : "items-import-template.csv";
    a.click();
    URL.revokeObjectURL(url);
  }

  async function onFile(e: ChangeEvent<HTMLInputElement>) {
    const file = e.target.files?.[0];
    e.target.value = "";
    if (!file) return;
    reset();
    setPicked(file.name);
    // refuse before reading a single byte: a huge or wrong file would freeze a phone
    const bad = checkImportFile(file);
    if (bad) { setFileProblem(bad); return; }
    setReading(true);
    try {
      const table = await readImportFile(file);
      const parsed = tableToRows(table);
      setProblems(parsed.problems);
      if (parsed.problems.some((p) => p.code !== "unknown_column") || parsed.rows.length === 0) {
        if (parsed.rows.length === 0 && parsed.problems.length === 0) setProblems([{ code: "empty_file" }]);
        return;
      }
      const next = { fileName: file.name, rows: parsed.rows, lines: parsed.lines };
      setLoaded(next);
      await check(next);
    } catch {
      setReadError(t("unreadable"));
    } finally {
      setReading(false);
    }
  }

  async function check(file: Loaded) {
    setValidateError(null); setCapErrors([]); setValidation(null);
    const res = await validate.submit({ companyId, rows: file.rows });
    if (!res) { setValidateError(network); return; }
    if (res.ok) { setValidation(res.data as ImportValidation); return; }
    const errs = ((res.detail as { errors?: ImportRowError[] } | undefined)?.errors ?? []).filter((x) => x.field === "rows");
    if (res.code === "VALIDATION_FAILED" && errs.length > 0) setCapErrors(errs);
    else setValidateError(message(res));
  }

  async function onApply() {
    if (!loaded || !validation?.valid) return;
    const res = await apply.submit({ companyId, rows: loaded.rows, fileName: loaded.fileName, requestId: ids.get() });
    if (res?.ok) { setDone(res.data as Done); notify.success(t("done", { items: (res.data as Done).items })); ids.reset(); }
    else ids.refused(res);
  }

  const rowErrors = new Map<number, ImportRowError[]>();
  for (const er of validation?.errors ?? []) rowErrors.set(er.row, [...(rowErrors.get(er.row) ?? []), er]);
  const clean = !!validation && validation.valid && validation.errors.length === 0;
  const badCount = rowErrors.size;

  const problemText = (p: TableProblem): string => {
    const header = (k: string) => (KEYS.has(k) ? HEADERS[k as keyof typeof HEADERS][lang === "ar" ? 0 : 1] : k);
    switch (p.code) {
      case "empty_file": return t("problem.empty");
      case "missing_column": return t("problem.missing", { column: header(p.column) });
      case "unknown_column": return t("problem.unknown", { column: p.column });
      case "duplicate_column": return t("problem.duplicate", { column: header(p.column) });
      case "too_many_rows": return fieldMessage(te, "rows", "too_many_rows", { max: p.max });
    }
  };
  const rowMessage = (er: ImportRowError): string => {
    const label = KEYS.has(er.field) ? HEADERS[er.field as keyof typeof HEADERS][lang === "ar" ? 0 : 1] : null;
    const text = fieldMessage(te, `import.${er.field}`, er.code, { max: IMPORT_MAX_ROWS });
    return label ? `${label}: ${text}` : text;
  };

  if (done) {
    return (
      <Card>
        <div className="mz-stack" data-testid="import-done">
          <p className="mz-body">{t("done", { items: done.items })}</p>
          <p className="mz-body">{t("doneDetail", { categories: done.categories, units: done.units, barcodes: done.barcodes, prices: done.prices })}</p>
          <div className="mz-row">
            <Button variant="primary" href={keepBranch(`/${companyId}/inventory/items`)}>{t("toItems")}</Button>
            <Button onClick={reset}>{t("another")}</Button>
          </div>
        </div>
      </Card>
    );
  }

  return (
    <div className="mz-stack mz-stack--lg">
      <Card>
        <div className="mz-stack">
          <p className="mz-body">{t("intro", { max: IMPORT_MAX_ROWS })}</p>
          <div className="mz-row">
            <Button onClick={downloadTemplate}>{t("template")}</Button>
          </div>
          {canManage ? (
            <div className="mz-field">
              <label className="mz-field__label" htmlFor="items-file">{t("file")}</label>
              <div className="mz-row">
                <input id="items-file" type="file" className="mz-file-native" accept=".xlsx,.csv" onChange={onFile}
                  disabled={!ready || reading || validate.pending || apply.pending} />
                <label htmlFor="items-file" className={`mz-btn${!ready || reading || validate.pending || apply.pending ? " is-disabled" : ""}`}>{t("choose")}</label>
                <span className="mz-meta" data-testid="import-file-name">{picked ? t("chosen", { name: picked }) : t("fileHint")}</span>
              </div>
              {!ready ? <span className="mz-field__hint">{t("loading")}</span> : null}
            </div>
          ) : <Banner tone="info">{t("noPermission")}</Banner>}
          {reading || validate.pending ? <p className="mz-body" role="status">{t("checking")}</p> : null}
          {fileProblem ? (
            <PageState tone="error">
              {fileProblem.code === "too_large" ? t("problem.tooLarge", { max: fileProblem.max }) : fileProblem.code === "wrong_type" ? t("problem.wrongType") : t("problem.empty")}
            </PageState>
          ) : null}
          {readError ? <PageState tone="error">{readError}</PageState> : null}
          {problems.length > 0 ? (
            <PageState tone="error"><ul className="mz-list">{problems.map((p, i) => <li key={i}>{problemText(p)}</li>)}</ul></PageState>
          ) : null}
          {capErrors.length > 0 ? (
            <PageState tone="error"><ul className="mz-list">{capErrors.map((er, i) => <li key={i}>{fieldMessage(te, "rows", er.code, { max: IMPORT_MAX_ROWS })}</li>)}</ul></PageState>
          ) : null}
          <ErrorAlert error={validateError} />
          <RecordedBefore answer={ids.earlier} list={`/${companyId}/inventory/items`} />
        </div>
      </Card>

      {loaded && validation ? (
        <Card>
          <div className="mz-stack">
            <p className="mz-body"><bdi>{loaded.fileName}</bdi></p>
            {clean ? (
              <Banner tone="info">{t("clean", { rows: validation.rows, items: validation.items })}</Banner>
            ) : (
              // C40 (nav N3): a price column with no list of that kind: «أنشئ قائمة الأسعار» for the holders
              <PageState tone="error" action={(validation?.errors ?? []).some((er) => er.code === "no_price_list") ? <FixLink fix={{ id: "priceLists" }} /> : undefined}>
                {t("hasErrors", { count: badCount })}
              </PageState>
            )}
            {validation.truncated ? <Banner tone="info">{t("truncated")}</Banner> : null}
            <div className="mz-table-wrap">
              <table className="mz-table mz-table--dense mz-table--cards">
                <thead>
                  <tr>
                    <th scope="col">{t("col.line")}</th>
                    <th scope="col">{HEADERS.code[lang === "ar" ? 0 : 1]}</th>
                    <th scope="col">{HEADERS.name_ar[lang === "ar" ? 0 : 1]}</th>
                    <th scope="col">{HEADERS.base_unit[lang === "ar" ? 0 : 1]}</th>
                    <th scope="col">{HEADERS.price_retail[lang === "ar" ? 0 : 1]}</th>
                    <th scope="col">{t("col.status")}</th>
                  </tr>
                </thead>
                <tbody>
                  {loaded.rows.map((r, i) => {
                    const n = i + 1;
                    const errs = rowErrors.get(n) ?? [];
                    const bad = errs.length > 0;
                    return (
                      <tr key={n} data-testid={`import-row-${n}`} data-bad={bad ? "true" : "false"} className={bad ? "is-bad" : ""}>
                        <td data-label={t("col.line")}>{fileLineOfRow(loaded.lines, n)}</td>
                        <td className="mz-col-name"><bdi dir="ltr">{r.code ?? "—"}</bdi></td>
                        <td data-label={HEADERS.name_ar[lang === "ar" ? 0 : 1]}>{r.name_ar ?? "—"}</td>
                        <td data-label={HEADERS.base_unit[lang === "ar" ? 0 : 1]}>{r.base_unit ?? "—"}</td>
                        <td data-label={HEADERS.price_retail[lang === "ar" ? 0 : 1]}>{r.price_retail ? <bdi dir="ltr">{r.price_retail.match(/^[\d.]+$/) ? fmtNum(r.price_retail) : r.price_retail}</bdi> : "—"}</td>
                        <td data-label={t("col.status")}>
                          {bad ? (
                            <ul className="mz-list">{errs.map((er, k) => <li key={k} className="mz-cell-bad">{rowMessage(er)}</li>)}</ul>
                          ) : <StatusBadge tone="posted">{t("ok")}</StatusBadge>}
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
            <ErrorAlert error={apply.error && !ids.earlier ? apply.error : null} />
            <div className="mz-row">
              <Button variant="primary" onClick={onApply} disabled={!clean || apply.pending || !canManage}>{apply.pending ? c("loading") : t("apply")}</Button>
              <Button onClick={reset} disabled={apply.pending}>{c("cancel")}</Button>
            </div>
            {!clean ? <p className="mz-body">{t("applyBlocked")}</p> : null}
          </div>
        </Card>
      ) : null}
    </div>
  );
}
