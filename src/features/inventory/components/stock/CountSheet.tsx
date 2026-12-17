"use client";

import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { useLocale, useTranslations } from "next-intl";
import { useRefusalError } from "@/lib/hooks/useRefusalError";
import { useRouter } from "next/navigation";
import { useMemo, useRef, useState } from "react";
import { Alert, ErrorAlert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { ConfirmDialog } from "@/components/ui/dialogs";
import { ItemPicker } from "@/components/ui/ItemPicker";
import { QuantityInput } from "@/components/ui/QuantityInput";
import { TextInput } from "@/components/ui/inputs";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { Row, Stack, StickyBar } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { Warning } from "@/lib/actions/result";
import type { BatchOption } from "@/types/stock";
import { cancelCountAction, countPreviewAction, postCountAction, recordCountAction, submitCountAction } from "../../actions";
import { DocWarnings, fetchItemStock, isConflict, PREVIEW_SAVE_MS, useDocErrors, useItemSearch } from "./doc-client";
import { QTY_DECIMALS, countChunks, countKey, countProgress, countStepMessage, keepUnsent, qtyDecimalsFor } from "./stock-model";
import type { LookupItem } from "@/types/inventory";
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
export function CountSheet({ companyId, fractions, count, lines, canCount, canPost, expected, preview }: {
  companyId: string;
  /** O22: unit id -> allows_fractions; a count is entered in the item's base unit. */
  fractions: Record<string, boolean>;
  count: { id: string; number: string; status: "in_progress" | "submitted" | "posted" | "cancelled"; branchId: string; warehouseId: string };
  lines: SheetLine[]; canCount: boolean; canPost: boolean;
  /** At review: the difference per line the page showed (counted − current book); checked again when posting is asked (R46). */
  expected?: Record<string, string | null>;
  /** Design previews: sample entries, and `slowSave` answers a save with «saved» after PREVIEW_SAVE_MS (3 s, no server). */
  preview?: { entries?: Record<string, string>; problems?: boolean; done?: string; slowSave?: boolean };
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
  const [error, setError, refusal] = useRefusalError();
  const [lineErrors, setLineErrors] = useState<Record<string, string>>({});
  const [done, setDone] = useState<{ text: string; data?: unknown; warnings?: Warning[] } | null>(preview?.done ? { text: preview.done } : null);
  // what the last save did; unlike `done` it does not end the counting
  const [savedNote, setSavedNote] = useState<string | null>(null);
  const [moved, setMoved] = useState<string | null>(null);
  const [dialog, setDialog] = useState<"submit" | "post" | "cancel" | null>(null);
  const [reason, setReason] = useState("");
  const ids = useRef(new Map<string, string>());
  const inputs = useRef(new Map<string, HTMLDivElement | null>());

  // an off-sheet line saved and re-read is on the sheet now: the sheet's copy wins
  const all = useMemo(() => { const onSheet = new Set(lines.map((l) => l.key)); return [...lines, ...extra.filter((x) => !onSheet.has(x.key))]; }, [lines, extra]);
  const entries: Record<string, CountEntry> = {};
  for (const l of all) if (texts[l.key] !== undefined) entries[l.key] = { itemId: l.itemId, batchId: l.batchId, text: texts[l.key], saved: l.counted };
  const decimalsOf = (itemId: string) => all.find((l) => l.itemId === itemId)?.decimals ?? QTY_DECIMALS;
  const { chunks, problems } = countChunks(entries, decimalsOf);
  const unsaved = chunks.reduce((n, c) => n + c.length, 0);
  // saved lines only: a typed entry counts once it is saved, a refused one never (I-2)
  const progress = countProgress(lines.map((l) => ({ countedQty: l.counted })));
  const refused = all.filter((l) => problems[l.key]);
  const q = filter.trim().toLowerCase();
  const matching = q ? all.filter((l) => l.item.toLowerCase().includes(q) || l.code.toLowerCase().includes(q) || (l.batch ?? "").toLowerCase().includes(q)) : all;
  const shown = matching.slice(0, SHOWN);
  const editable = count.status === "in_progress" && canCount && !done;

  /**
   * A scanned or picked item: its sheet line(s) come first; an item not on the sheet gets a new line (per batch for a tracked one: a
   * placeholder whose batch is chosen; scanning it again adds one more while unchosen batches remain). Updates are functional, so a
   * second scan that arrives before the first one's batches does not lose either (I-6).
   */
  async function jump(item: LookupItem | null) {
    if (!item) return;
    const label = locale === "en" && item.nameEn ? item.nameEn : item.nameAr;
    const onSheet = lines.filter((l) => l.itemId === item.id);
    if (onSheet.length) { setFilter(item.code); setTimeout(() => inputs.current.get(onSheet[0].key)?.querySelector("input")?.focus(), 0); return; }
    const baseUnit = item.units.find((u) => u.factor === "1") ?? item.units[0];
    const unit = baseUnit?.nameAr ?? "";
    const base = { itemId: item.id, item: label, code: item.code, unit, decimals: qtyDecimalsFor({ isWeighed: item.isWeighed, baseUnitId: baseUnit?.unitId ?? null }, baseUnit?.unitId ?? "", fractions), counted: null as string | null, batch: null as string | null };
    setFilter(item.code);
    const stock = await fetchItemStock(companyId, item.id, count.warehouseId);
    setExtra((cur) => {
      const mine = cur.filter((x) => x.itemId === item.id);
      if (stock?.trackBatches && stock.batches.length) {
        if (mine.some((x) => x.key.endsWith(":?"))) return cur;
        if (mine.length >= stock.batches.length) return cur;
        return [...cur, { ...base, key: countKey(item.id, "?"), batchId: null, batches: stock.batches.filter((b) => !mine.some((x) => x.batchId === b.id)) }];
      }
      return mine.length ? cur : [...cur, { ...base, key: countKey(item.id, null), batchId: null }];
    });
  }

  async function save(): Promise<boolean> {
    setError(null); setSavedNote(null);
    if (Object.keys(problems).length) return false;
    if (extra.some((l) => l.key.endsWith(":?"))) { setError(tc("problems.batch")); return false; }
    const textsAtStart = texts;
    setPending(true);
    // what this save sends, by sheet line: only those entries are cleared once acknowledged (N-2)
    const sent: Record<string, string> = {};
    // (an off-sheet line stays in `extra` until the re-read brings it as a sheet line, which then wins in `all`)
    const clearAcknowledged = () => setTexts((cur) => keepUnsent(cur, sent));
    try {
      let saved = 0;
      for (const chunk of chunks) {
        const sig = JSON.stringify(chunk);
        let requestId = ids.current.get(sig);
        if (!requestId) { requestId = crypto.randomUUID(); ids.current.set(sig, requestId); }
        const call = preview?.slowSave
          ? new Promise<{ ok: true; data: unknown }>((done) => setTimeout(() => done({ ok: true, data: {} }), PREVIEW_SAVE_MS))
          : recordCountAction({ companyId, countId: count.id, requestId, lines: chunk });
        const res = await call.catch(() => undefined);
        if (!res) { if (saved) { clearAcknowledged(); router.refresh(); } setError(docErrors(undefined, true).form); return false; }
        if (!res.ok) {
          if (isConflict(res)) ids.current.delete(sig);
          const e = docErrors(res);
          // a line error names the line of this call: map it back to the sheet line
          setLineErrors(Object.fromEntries(Object.entries(e.lines).map(([n, m]) => { const c = chunk[Number(n) - 1]; return [countKey(c.itemId, c.batchId ?? null), m]; })));
          setError(e.form, res);
          if (saved) { clearAcknowledged(); router.refresh(); }
          return false;
        }
        for (const c of chunk) { const k = countKey(c.itemId, c.batchId ?? null); sent[k] = textsAtStart[k]; }
        saved += chunk.length;
      }
      setLineErrors({});
      if (saved) setSavedNote(t("savedN", { count: saved }));
      clearAcknowledged();
      router.refresh();
      return true;
    } finally {
      setPending(false);
    }
  }

  /** Sending for review needs every typed entry saved: a refused number (a comma, too many decimals) blocks it with its lines named (I-2). */
  function askSubmit() {
    setError(null);
    if (refused.length) { setError(t("submitBlocked", { items: refused.map((l) => l.item).join("، ") })); return; }
    if (extra.some((l) => l.key.endsWith(":?"))) { setError(tc("problems.batch")); return; }
    setDialog("submit");
  }

  /** Before posting, the differences are read again: if the book moved since the page was read, the page shows the new ones. */
  async function askPost() {
    setError(null); setMoved(null);
    const res = await countPreviewAction({ companyId, countId: count.id }).catch(() => undefined);
    // the figures could not be read again now: say so; the post computes them under its locks anyway (m-g)
    if (!res?.ok) setMoved(t("recheckFailed"));
    else if (expected) {
      const changed = res.data.filter((p) => (expected[p.lineId] ?? null) !== p.diffQty).length;
      if (changed) { setMoved(t("diffsChanged", { count: changed })); router.refresh(); }
    }
    setDialog("post");
  }

  async function step(kind: "submit" | "post" | "cancel") {
    if (kind === "submit" && unsaved > 0 && !(await save())) { setDialog(null); return; }
    setPending(true); setError(null);
    try {
      const call = kind === "submit" ? submitCountAction({ companyId, countId: count.id })
        : kind === "post" ? postCountAction({ companyId, countId: count.id }) : cancelCountAction({ companyId, countId: count.id, reason });
      const res = await call.catch(() => undefined);
      if (!res || !res.ok) { setError(docErrors(res, !res).form, res); return; }
      setDialog(null);
      const m = countStepMessage(kind, res.data as { alreadyDone?: boolean; adjusted?: number });
      setDone({ text: t(m.key, m.values), data: res.data, warnings: res.warnings });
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
      <LeaveGuard when={unsaved > 0 && !pending && !done} messages={ui.leave} />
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
                onPick={(o) => { search.setQuery(""); void jump(search.byId(o.id)); }}
                onEnter={(code) => search.enter(code, (it) => void jump(it))}
                loading={search.loading} loadingLabel={tc("searching")} emptyLabel={tc("noItem")} countLabel={ui.pickerCount} />
            ) : null}
            <TextInput label={t("find")} type="search" value={filter} onChange={(e) => setFilter(e.target.value)} hint={t("showing", { shown: shown.length, total: matching.length })} />
            <DataTable editable gridFrom="md" label={t("entry")} rows={shown} rowKey={(l) => l.key} rowError={problemOf} errorSummary={ui.tableErrors}
              rowState={(l) => (problemOf(l) || problems[l.key] ? "bad" : undefined)}
              columns={[
                { key: "item", header: tc("item"), kind: "name", cell: (l) => <Stack><Text as="span">{l.item}</Text><Text variant="code">{l.code}</Text></Stack> },
                {
                  key: "batch", header: tc("batch"), size: "xl", cell: (l) => {
                    const choices = (l as SheetLine & { batches?: BatchOption[] }).batches;
                    if (choices && l.key.endsWith(":?")) {
                      return (
                        <SearchSelect compact labelHidden label={`${tc("batch")} — ${l.item}`} messages={ui.select} value="" placeholder={tc("chooseBatch")}
                          onChange={(v) => setExtra((cur) => cur.map((x) => x.key === l.key ? { ...x, key: countKey(x.itemId, v), batchId: v, batch: choices.find((b) => b.id === v)?.batchNo ?? null } : x))}
                          options={choices.map((b) => ({ value: b.id, label: `${b.batchNo}${b.expiryDate ? ` · ${tc("batchExpiry", { date: fmtIsoDate(b.expiryDate) })}` : ""}` }))} />
                      );
                    }
                    return l.batch ?? "—";
                  },
                },
                {
                  key: "counted", header: t("counted"), size: "l", cell: (l) => editable ? (
                    <div ref={(el) => { inputs.current.set(l.key, el); }}>
                      <QuantityInput labelHidden label={`${t("counted")} — ${l.item}${l.batch ? ` ${l.batch}` : ""}`} value={texts[l.key] ?? l.counted ?? ""} unit={l.unit}
                        decimals={l.decimals} messages={ui.quantity} hint={l.counted === null && texts[l.key] === undefined ? t("notCounted") : undefined}
                        onChange={(v) => setTexts((cur) => ({ ...cur, [l.key]: v }))} />
                    </div>
                  ) : <Text variant="num" as="span">{l.counted === null ? t("notCounted") : `${fmtNum(l.counted)} ${l.unit}`}</Text>,
                },
              ]} />
            <ErrorAlert error={dialog ? null : error} refusal={refusal} />
            {editable ? (
              <StickyBar>
                <Row>
                  <Button variant="primary" onClick={() => void save()} pending={pending} pendingLabel={t("saving")} disabled={unsaved === 0}>{t("save")}</Button>
                  {unsaved ? <Text variant="meta" as="span">{t("unsaved", { count: unsaved })}</Text> : null}
                  {/* they wait for a save in flight: its result decides what is sent (minor 2) */}
                  <Button onClick={askSubmit} disabled={pending}>{t("submit")}</Button>
                  <Button variant="danger" onClick={() => setDialog("cancel")} disabled={pending}>{t("cancel")}</Button>
                </Row>
              </StickyBar>
            ) : null}
          </Stack>
        </Card>
      ) : null}
      {count.status === "submitted" && canPost && !done ? (
        <Row>
          <Button variant="primary" onClick={() => void askPost()}>{t("post")}</Button>
          <Button variant="danger" onClick={() => setDialog("cancel")}>{t("cancel")}</Button>
        </Row>
      ) : null}
      {count.status === "submitted" ? <ErrorAlert error={dialog ? null : error} refusal={refusal} /> : null}

      <ConfirmDialog open={dialog === "submit"} title={t("submitTitle")} onClose={() => setDialog(null)} onConfirm={() => void step("submit")} confirmLabel={t("submit")}
        cancelLabel={tc("back")} pending={pending} stall={{ message: ui.stalled }} notices={<ErrorAlert error={error} refusal={refusal} />}>
        <Text>{t("submitConfirm")}</Text>
        <Text>{t("progress", { counted: progress.counted, total: progress.total })}</Text>
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "post"} title={t("postTitle")} onClose={() => setDialog(null)} onConfirm={() => void step("post")} confirmLabel={t("post")}
        cancelLabel={tc("back")} pending={pending} stall={{ message: ui.stalled }} notices={<ErrorAlert error={error} refusal={refusal} />}>
        {moved ? <Alert tone="warning">{moved}</Alert> : null}
        <Text>{t("postConfirm")}</Text>
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "cancel"} title={t("cancelTitle")} onClose={() => { setDialog(null); setReason(""); }} onConfirm={() => void step("cancel")}
        confirmLabel={t("cancel")} cancelLabel={tc("back")} tone="danger" pending={pending} notices={<ErrorAlert error={error} refusal={refusal} />}
        reason={{ label: t("cancelReason"), value: reason, onChange: setReason }}>
        <Text>{t("cancelConfirm")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
