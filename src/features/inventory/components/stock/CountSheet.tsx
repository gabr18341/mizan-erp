"use client";

import { useLocale, useTranslations } from "next-intl";
import { useRouter } from "next/navigation";
import { useMemo, useRef, useState } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { QuantityInput } from "@/components/ui/QuantityInput";
import { Select, TextInput } from "@/components/ui/inputs";
import { Row, Stack, StickyBar } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { Warning } from "@/lib/actions/result";
import type { BatchOption } from "@/types/stock";
import { cancelCountAction, postCountAction, recordCountAction, submitCountAction } from "../../actions";
import { DocWarnings, fetchItemStock, isConflict, useDocErrors, useItemSearch } from "./doc-client";
import { countChunks, countKey, countProgress } from "./stock-model";
import type { CountEntry } from "./stock-model";
import { fmtIsoDate, fmtNum } from "./stock-format";

export type SheetLine = { key: string; itemId: string; batchId: string | null; item: string; code: string; batch: string | null; unit: string; decimals: number; counted: string | null };

const SHOWN = 100;

/**
 * The count sheet (aggregated entry): find a line by scanning or searching and type the TOTAL counted in the base unit; the last value
 * typed is the one saved (stock_count_record, last value wins). Saving sends only what changed, in calls of at most 500 lines, each
 * with its own request id (safe to retry). Book quantities are not shown while counting. An item in the count's scope but not on the
 * sheet can be added; the server decides whether it belongs.
 */
export function CountSheet({ companyId, count, lines, canCount, canPost, preview }: {
  companyId: string;
  count: { id: string; number: string; status: "in_progress" | "submitted" | "posted" | "cancelled"; branchId: string; warehouseId: string };
  lines: SheetLine[]; canCount: boolean; canPost: boolean;
  preview?: { entries?: Record<string, string>; problems?: boolean; done?: string };
}) {
  const t = useTranslations("inventory.stock.counts");
  const tc = useTranslations("inventory.stock.common");
  const locale = useLocale();
  const ui = useUiMessages();
  const router = useRouter();
  const docErrors = useDocErrors();
  const search = useItemSearch(companyId, count.branchId);
  const [extra, setExtra] = useState<(SheetLine & { batches?: BatchOption[] })[]>([]);
  const [texts, setTexts] = useState<Record<string, string>>(preview?.entries ?? {});
  const [filter, setFilter] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [lineErrors, setLineErrors] = useState<Record<string, string>>({});
  const [done, setDone] = useState<{ text: string; data?: unknown; warnings?: Warning[] } | null>(preview?.done ? { text: preview.done } : null);
  // what the last save did; unlike `done` it does not end the counting
  const [savedNote, setSavedNote] = useState<string | null>(null);
  const [dialog, setDialog] = useState<"submit" | "post" | "cancel" | null>(null);
  const [reason, setReason] = useState("");
  const ids = useRef(new Map<string, string>());
  const inputs = useRef(new Map<string, HTMLDivElement | null>());

  const all = useMemo(() => [...lines, ...extra], [lines, extra]);
  const entries: Record<string, CountEntry> = {};
  for (const l of all) if (texts[l.key] !== undefined) entries[l.key] = { itemId: l.itemId, batchId: l.batchId, text: texts[l.key], saved: l.counted };
  const decimalsOf = (itemId: string) => all.find((l) => l.itemId === itemId)?.decimals ?? 6;
  const { chunks, problems } = countChunks(entries, decimalsOf);
  const unsaved = chunks.reduce((n, c) => n + c.length, 0);
  const progress = countProgress(all.map((l) => ({ countedQty: texts[l.key]?.trim() ? texts[l.key] : l.counted })));
  const q = filter.trim().toLowerCase();
  const matching = q ? all.filter((l) => l.item.toLowerCase().includes(q) || l.code.toLowerCase().includes(q) || (l.batch ?? "").toLowerCase().includes(q)) : all;
  const shown = matching.slice(0, SHOWN);
  const editable = count.status === "in_progress" && canCount && !done;

  /** A scanned or picked item: its sheet line(s) come first; an item not on the sheet gets a new line (per batch for a tracked item). */
  async function jump(itemId: string | undefined, label: string, code: string) {
    search.setQuery("");
    if (!itemId) return;
    const onSheet = all.filter((l) => l.itemId === itemId);
    if (onSheet.length) { setFilter(code); setTimeout(() => inputs.current.get(onSheet[0].key)?.querySelector("input")?.focus(), 0); return; }
    const stock = await fetchItemStock(companyId, itemId, count.warehouseId);
    const base = { itemId, item: label, code, unit: "", decimals: 6, counted: null as string | null, batch: null as string | null };
    const added = stock?.trackBatches && stock.batches.length
      ? [{ ...base, key: countKey(itemId, "?"), batchId: null, batches: stock.batches }]
      : [{ ...base, key: countKey(itemId, null), batchId: null }];
    setExtra([...extra, ...added]);
    setFilter(code);
  }

  async function save(): Promise<boolean> {
    setError(null); setSavedNote(null);
    if (Object.keys(problems).length) return false;
    if (extra.some((l) => l.key.endsWith(":?"))) { setError(tc("problems.batch")); return false; }
    setPending(true);
    try {
      let saved = 0;
      for (const chunk of chunks) {
        const sig = JSON.stringify(chunk);
        let requestId = ids.current.get(sig);
        if (!requestId) { requestId = crypto.randomUUID(); ids.current.set(sig, requestId); }
        const res = await recordCountAction({ companyId, countId: count.id, requestId, lines: chunk }).catch(() => undefined);
        if (!res) { setError(docErrors(undefined, true).form); return false; }
        if (!res.ok) {
          if (isConflict(res)) ids.current.delete(sig);
          const e = docErrors(res);
          // a line error names the line of this call: map it back to the sheet line
          setLineErrors(Object.fromEntries(Object.entries(e.lines).map(([n, m]) => { const c = chunk[Number(n) - 1]; return [countKey(c.itemId, c.batchId ?? null), m]; })));
          setError(e.form);
          return false;
        }
        saved += chunk.length;
      }
      setLineErrors({});
      if (saved) setSavedNote(t("savedN", { count: saved }));
      setTexts({}); setExtra([]);
      router.refresh();
      return true;
    } finally {
      setPending(false);
    }
  }

  async function step(kind: "submit" | "post" | "cancel") {
    if (kind === "submit" && unsaved > 0 && !(await save())) { setDialog(null); return; }
    setPending(true); setError(null);
    try {
      const call = kind === "submit" ? submitCountAction({ companyId, countId: count.id })
        : kind === "post" ? postCountAction({ companyId, countId: count.id }) : cancelCountAction({ companyId, countId: count.id, reason });
      const res = await call.catch(() => undefined);
      if (!res || !res.ok) { setError(docErrors(res, !res).form); return; }
      setDialog(null);
      const d = res.data as { adjusted?: number };
      setDone({ text: kind === "submit" ? t("submitted") : kind === "post" ? t("posted", { adjusted: d.adjusted ?? 0 }) : t("cancelled"), data: res.data, warnings: res.warnings });
      router.refresh();
    } finally {
      setPending(false);
    }
  }

  const problemOf = (l: SheetLine) => {
    // a malformed number is shown under its own field (QuantityInput); the line carries the server's answer
    return lineErrors[l.key];
  };

  return (
    <Stack>
      {done ? <Alert tone="success">{done.text}</Alert> : null}
      {done ? <DocWarnings data={done.data} warnings={done.warnings} /> : null}
      {savedNote && !done ? <Alert tone="success">{savedNote}</Alert> : null}
      {count.status === "in_progress" ? (
        <Card>
          <Stack>
            <Heading>{t("entry")}</Heading>
            <Text>{t("entryIntro")}</Text>
            <Text variant="meta">{t("zeroHint")} {t("blind")}</Text>
            <Text testId="count-progress">{t("progress", { counted: progress.counted, total: progress.total })}</Text>
            {editable ? (
              <ItemPicker label={tc("addItem")} hint={tc("pickHint")} query={search.query} onQueryChange={search.setQuery} options={search.options}
                onPick={(o) => void jump(o.id, o.primary, o.secondary ?? "")}
                onEnter={(code) => void search.exact(code).then((it) => jump(it?.id, it ? (locale === "en" && it.nameEn ? it.nameEn : it.nameAr) : "", it?.code ?? code))}
                loading={search.loading} loadingLabel={tc("searching")} emptyLabel={tc("noItem")} countLabel={ui.pickerCount} />
            ) : null}
            <TextInput label={t("find")} type="search" value={filter} onChange={(e) => setFilter(e.target.value)} hint={t("showing", { shown: shown.length, total: matching.length })} />
            <DataTable editable label={t("entry")} rows={shown} rowKey={(l) => l.key} rowError={problemOf} errorSummary={ui.tableErrors}
              rowState={(l) => (problemOf(l) || problems[l.key] ? "bad" : undefined)}
              columns={[
                { key: "item", header: tc("item"), kind: "name", cell: (l) => <Stack><Text as="span">{l.item}</Text><Text variant="code">{l.code}</Text></Stack> },
                {
                  key: "batch", header: tc("batch"), cell: (l) => {
                    const choices = (l as SheetLine & { batches?: BatchOption[] }).batches;
                    if (choices && l.key.endsWith(":?")) {
                      return (
                        <Select labelHidden label={`${tc("batch")} — ${l.item}`} value="" onChange={(e) => setExtra(extra.map((x) => x.key === l.key ? { ...x, key: countKey(x.itemId, e.target.value), batchId: e.target.value, batch: choices.find((b) => b.id === e.target.value)?.batchNo ?? null } : x))}>
                          <option value="">{tc("chooseBatch")}</option>
                          {choices.map((b) => <option key={b.id} value={b.id}>{b.batchNo}{b.expiryDate ? ` · ${tc("batchExpiry", { date: fmtIsoDate(b.expiryDate) })}` : ""}</option>)}
                        </Select>
                      );
                    }
                    return l.batch ?? "—";
                  },
                },
                {
                  key: "counted", header: t("counted"), cell: (l) => editable ? (
                    <div ref={(el) => { inputs.current.set(l.key, el); }}>
                      <QuantityInput labelHidden label={`${t("counted")} — ${l.item}${l.batch ? ` ${l.batch}` : ""}`} value={texts[l.key] ?? l.counted ?? ""} unit={l.unit}
                        decimals={l.decimals} messages={ui.quantity} hint={l.counted === null && texts[l.key] === undefined ? t("notCounted") : undefined}
                        onChange={(v) => setTexts({ ...texts, [l.key]: v })} />
                    </div>
                  ) : <Text variant="num" as="span">{l.counted === null ? t("notCounted") : `${fmtNum(l.counted)} ${l.unit}`}</Text>,
                },
              ]} />
            <ErrorAlert error={dialog ? null : error} />
            {editable ? (
              <StickyBar>
                <Row>
                  <Button variant="primary" onClick={() => void save()} pending={pending} pendingLabel={t("saving")} disabled={unsaved === 0}>{t("save")}</Button>
                  {unsaved ? <Text variant="meta" as="span">{t("unsaved", { count: unsaved })}</Text> : null}
                  <Button onClick={() => { setError(null); setDialog("submit"); }}>{t("submit")}</Button>
                  <Button variant="danger" onClick={() => setDialog("cancel")}>{t("cancel")}</Button>
                </Row>
              </StickyBar>
            ) : null}
          </Stack>
        </Card>
      ) : null}
      {count.status === "submitted" && canPost && !done ? (
        <Row>
          <Button variant="primary" onClick={() => { setError(null); setDialog("post"); }}>{t("post")}</Button>
          <Button variant="danger" onClick={() => setDialog("cancel")}>{t("cancel")}</Button>
        </Row>
      ) : null}
      {count.status === "submitted" ? <ErrorAlert error={dialog ? null : error} /> : null}

      <ConfirmDialog open={dialog === "submit"} title={t("submitTitle")} onClose={() => setDialog(null)} onConfirm={() => void step("submit")} confirmLabel={t("submit")}
        cancelLabel={tc("back")} pending={pending} stall={{ message: ui.stalled }} notices={<ErrorAlert error={error} />}>
        <Text>{t("submitConfirm")}</Text>
        <Text>{t("progress", { counted: progress.counted, total: progress.total })}</Text>
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "post"} title={t("postTitle")} onClose={() => setDialog(null)} onConfirm={() => void step("post")} confirmLabel={t("post")}
        cancelLabel={tc("back")} pending={pending} stall={{ message: ui.stalled }} notices={<ErrorAlert error={error} />}>
        <Text>{t("postConfirm")}</Text>
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "cancel"} title={t("cancelTitle")} onClose={() => { setDialog(null); setReason(""); }} onConfirm={() => void step("cancel")}
        confirmLabel={t("cancel")} cancelLabel={tc("back")} tone="danger" pending={pending} notices={<ErrorAlert error={error} />}
        reason={{ label: t("cancelReason"), value: reason, onChange: setReason }}>
        <Text>{t("cancelConfirm")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
