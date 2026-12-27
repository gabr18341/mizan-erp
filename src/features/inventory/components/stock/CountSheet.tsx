"use client";

import { LeaveGuard } from "@/components/ui/LeaveGuard";
import { useLocale, useTranslations } from "next-intl";
import { useRefusalError } from "@/lib/hooks/useRefusalError";
import { useEffect, useMemo, useRef, useState } from "react";
import { flushSync } from "react-dom";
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
import { ofThisPage, useNotify } from "@/lib/hooks/useNotify";
import { useSettledRefresh } from "@/lib/hooks/useSettledRefresh";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { BatchOption } from "@/types/stock";
import { cancelCountAction, countReviewAction, postCountAction, recordCountAction, submitCountAction } from "../../actions";
import { fetchItemStock, isConflict, PREVIEW_SAVE_MS, useDocErrors, useItemSearch, useSayWarnings } from "./doc-client";
import { tillWarnings } from "@/lib/inventory/counts";
import type { CountTillWarning } from "@/types/stock";
import { FixLink } from "@/components/ui/FixLink";
import { TillWarnings, useTillWarningText } from "./TillWarnings";
import { QTY_DECIMALS, changedCounts, countChunks, countKey, countProgress, countRequestIds, countStepMessage, isBlankCount, keepUnsent, qtyDecimalsFor } from "./stock-model";
import type { LookupItem } from "@/types/inventory";
import { useErrorState } from "@/lib/hooks/useErrorState";
import type { CountCall, CountEntry } from "./stock-model";
import { fmtIsoDate, fmtNum } from "./stock-format";

/** An answer about the call itself: the server took nothing of it and never will under this id. Any other refusal (the session, the permission, no word from the
 * database) says nothing of an earlier try whose answer was lost: the call keeps its id. */
const ENDS_CALL = new Set(["VALIDATION_FAILED", "DUPLICATE", "NOT_FOUND", "DOCUMENT_NOT_DRAFT"]);

export type SheetLine = { key: string; itemId: string; batchId: string | null; item: string; code: string; batch: string | null; unit: string; decimals: number; counted: string | null };

const SHOWN = 100;

/**
 * The count sheet (aggregated entry): find a line by scanning or searching and type the TOTAL counted in the base unit; the last value
 * typed is the one saved (stock_count_record, last value wins). The moment of the save is the moment of the count (T014), so a line saves
 * itself when its field is left or Enter is pressed; «save» sends what is left (a refused line, a lost answer), in calls of at most 500 lines,
 * each with its own request id (safe to retry). Saves go one after another, and a line the server has taken is not sent again unless it is typed again: a second
 * send would move the moment of its count (C-5). A recorded count cannot be cleared (stock_count_record refuses an empty quantity): a field left blank shows again the
 * number the server holds, so the sheet never shows something else than what goes to the review. Book quantities are not shown while counting. An item in the count's scope but not on the
 * sheet can be added; the server decides whether it belongs.
 */
export function CountSheet({ companyId, fractions, count, lines, canCount, canPost, expected, tills, preview }: {
  companyId: string;
  /** O22: unit id -> allows_fractions; a count is entered in the item's base unit. */
  fractions: Record<string, boolean>;
  count: { id: string; number: string; status: "in_progress" | "submitted" | "posted" | "cancelled"; branchId: string; warehouseId: string };
  lines: SheetLine[]; canCount: boolean; canPost: boolean;
  /** At review: the difference per line the page showed (counted − current book); checked again when posting is asked (R46). */
  expected?: Record<string, string | null>;
  /** At review, for who may post: the tills to check first, as the page read them; read again when posting is asked. */
  tills?: CountTillWarning[];
  /** Design previews: sample entries, and `slowSave` answers a save with «saved» after PREVIEW_SAVE_MS (3 s, no server). */
  preview?: { entries?: Record<string, string>; problems?: boolean; done?: string; slowSave?: boolean; tills?: CountTillWarning[] };
}) {
  const t = useTranslations("inventory.stock.counts");
  const tc = useTranslations("inventory.stock.common");
  const locale = useLocale();
  const ui = useUiMessages();
  const notify = useNotify();
  const { refresh, settling } = useSettledRefresh();
  const sayWarnings = useSayWarnings();
  const tillText = useTillWarningText();
  const docErrors = useDocErrors();
  const search = useItemSearch(companyId, count.branchId);
  const [extra, setExtra] = useState<(SheetLine & { batches?: BatchOption[] })[]>([]);
  const [texts, setTexts] = useState<Record<string, string>>(preview?.entries ?? {});
  // what is typed and not taken yet, as it is NOW: `texts` is its copy for the screen, and follows with the next render. A save in the queue starts before that
  // render, so it reads this one (C-5)
  const typed = useRef(texts);
  const setTyped = (next: Record<string, string>) => { typed.current = next; setTexts(next); };
  const [filter, setFilter] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError, refusal] = useRefusalError();
  const [lineErrors, setLineErrors] = useErrorState<Record<string, string>>({});
  // lines saved by leaving their field: the field says so, and the next press of «save» counts them in its note
  const unsaid = useRef(new Set<string>());
  const [moved, setMoved] = useState<string | null>(null);
  // the lines whose record changed between the confirmation and the submit; what the dialog of the post showed when it was read (null: it could not be read)
  const [changed, setChanged] = useState<string[]>([]);
  const [reviewed, setReviewed] = useState<string | null>(null);
  const [dialog, setDialog] = useState<"submit" | "post" | "cancel" | null>(null);
  const [reason, setReason] = useState("");
  const [ids] = useState(() => countRequestIds(() => crypto.randomUUID()));
  // what this page saved since the sheet was read: shown and counted at once, without reading the whole sheet again for each line
  const [savedHere, setSavedHere] = useState<Record<string, string>>({});
  const savedNow = useRef(savedHere); // the same, as it is NOW (see `typed`)
  // the lines cleared, whose number was shown again: said under the field and before the review
  const [kept, setKept] = useState<string[]>([]);
  // the lines on their way now, and the saves, one after another: a line's save never overtakes an earlier one of the same line
  const [sending, setSending] = useState<Record<string, string>>({});
  const queue = useRef<Promise<unknown>>(Promise.resolve());
  const confirming = useRef(false);
  const refusals = useRef(new Map<string, number>());
  const [checkTills, setCheckTills] = useState<CountTillWarning[] | null>(null);
  const tillsNow = checkTills ?? preview?.tills ?? tills ?? [];
  const inputs = useRef(new Map<string, HTMLDivElement | null>());

  // an off-sheet line saved and re-read is on the sheet now: the sheet's copy wins
  const all = useMemo(() => {
    const onSheet = new Set(lines.map((l) => l.key));
    return [...lines, ...extra.filter((x) => !onSheet.has(x.key))].map((l) => (savedHere[l.key] === undefined ? l : { ...l, counted: savedHere[l.key] }));
  }, [lines, extra, savedHere]);
  const entriesOf = (of: Record<string, string>, sheet: SheetLine[]) => {
    const out: Record<string, CountEntry> = {};
    for (const l of sheet) if (of[l.key] !== undefined) out[l.key] = { itemId: l.itemId, batchId: l.batchId, text: of[l.key], saved: l.counted };
    return out;
  };
  const decimalsOf = (itemId: string) => all.find((l) => l.itemId === itemId)?.decimals ?? QTY_DECIMALS;
  const { problems } = countChunks(entriesOf(texts, all), decimalsOf);
  // the saves run later than the render that asked for them: they read the lines and what is typed then
  const latest = useRef(all);
  useEffect(() => { latest.current = all; });
  const typedNow = () => entriesOf(typed.current, latest.current.map((l) => ({ ...l, counted: savedNow.current[l.key] ?? l.counted })));
  /** The fields that show something else than what the server holds, or may hold: a number not taken yet, a blank over a recorded count. */
  const differing = (of: Record<string, CountEntry>) => Object.entries(of).filter(([key, e]) => !isBlankCount(e.text) || e.saved !== null || ids.holds(key)).length;
  const unsentNow = () => differing(typedNow());
  const unsaved = differing(entriesOf(texts, all)) - Object.keys(problems).length;
  // saved lines only: a typed entry counts once it is saved, a refused one never (I-2)
  const sheetKeys = new Set(lines.map((l) => l.key));
  const progress = countProgress(all.filter((l) => sheetKeys.has(l.key) || l.counted !== null).map((l) => ({ countedQty: l.counted })));
  // the count as the fields show it: what the dialog of the review sums up, and so what is confirmed there
  const onFields: Record<string, string | null> = {};
  for (const l of all) if (!l.key.endsWith(":?")) onFields[l.key] = texts[l.key] === undefined ? l.counted : (countChunks(entriesOf(texts, [l]), decimalsOf).chunks[0]?.[0].countedQty ?? null);
  const recordedNow = () => Object.fromEntries(latest.current.filter((l) => !l.key.endsWith(":?")).map((l) => [l.key, savedNow.current[l.key] ?? l.counted]));
  const refused = all.filter((l) => problems[l.key]);
  const q = filter.trim().toLowerCase();
  const matching = q ? all.filter((l) => l.item.toLowerCase().includes(q) || l.code.toLowerCase().includes(q) || (l.batch ?? "").toLowerCase().includes(q)) : all;
  const shown = matching.slice(0, SHOWN);
  const editable = count.status === "in_progress" && canCount;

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

  /** A number typed: from here on it is a new count of the line, also when it is the number of a save still on its way. */
  function type(key: string, text: string) {
    ids.typed(key, isBlankCount(text));
    setTyped({ ...typed.current, [key]: text });
    setKept((cur) => (cur.includes(key) ? cur.filter((k) => k !== key) : cur));
    setSending((cur) => { const { [key]: was, ...rest } = cur; return was === undefined ? cur : rest; });
  }

  const inTurn = <T,>(run: () => Promise<T>): Promise<T> => {
    const mine = queue.current.then(run, run);
    queue.current = mine.catch(() => undefined);
    return mine;
  };

  const focused = (key: string) => inputs.current.get(key)?.contains(document.activeElement) ?? false;

  /** The fields left blank show again what the server holds. Never the field someone is in: he may be about to type, and the digits would join the old number. */
  function showRecorded(key?: string) {
    const blank = Object.entries(typedNow()).filter(([k, e]) => (key === undefined || k === key) && isBlankCount(e.text) && !ids.holds(k) && !focused(k));
    if (!blank.length) return;
    const keys = blank.map(([k]) => k);
    // drawn at once: who enters the field after the look at the focus finds the number there, it does not come under his digits
    flushSync(() => {
      setTyped(Object.fromEntries(Object.entries(typed.current).filter(([k]) => !keys.includes(k))));
      setLineErrors((cur) => Object.fromEntries(Object.entries(cur).filter(([k]) => !keys.includes(k))));
      setKept((cur) => [...new Set([...cur, ...blank.filter(([, e]) => e.saved !== null).map(([k]) => k)])]);
    });
  }

  /** Sends one call; only what was sent is cleared once acknowledged (N-2). `at`: what was typed when the call was made up. */
  async function send({ id: requestId, lines: chunk }: CountCall, at = typed.current): Promise<"taken" | "refused" | "lost"> {
    const keys = chunk.map((c) => countKey(c.itemId, c.batchId ?? null));
    const call = preview?.slowSave
      ? new Promise<{ ok: true; data: unknown }>((ready) => setTimeout(() => ready({ ok: true, data: {} }), PREVIEW_SAVE_MS))
      : recordCountAction({ companyId, countId: count.id, requestId, lines: chunk });
    const res = await call.catch(() => undefined);
    if (!res) { setError(docErrors(undefined, true).form); return "lost"; }
    if (!res.ok) {
      const ended = isConflict(res) || ENDS_CALL.has(res.code);
      if (ended) ids.ended(requestId);
      const times = (refusals.current.get(requestId) ?? 0) + 1;
      refusals.current.set(requestId, times);
      const e = docErrors(res);
      // a line error names the line of this call: map it back to the sheet line
      setLineErrors((cur) => ({ ...cur, ...Object.fromEntries(Object.entries(e.lines).map(([n, m]) => [keys[Number(n) - 1], m])) }));
      // the call keeps its id and its lines: only the page read again tells what was taken
      setError(!ended && times >= 3 ? [e.form, t("refusedAgain")].filter(Boolean).join(" ") : e.form, res);
      return "refused";
    }
    // a line typed again since it was sent stays, still unsaved
    const taken = Object.fromEntries(ids.answered(chunk, requestId).map((k) => [k, at[k]]));
    savedNow.current = { ...savedNow.current, ...Object.fromEntries(chunk.map((c, i) => [keys[i], c.countedQty])) };
    setSavedHere(savedNow.current);
    setTyped(keepUnsent(typed.current, taken));
    setLineErrors((cur) => Object.fromEntries(Object.entries(cur).filter(([k]) => !keys.includes(k))));
    keys.forEach((k) => unsaid.current.add(k));
    return "taken";
  }

  /**
   * Sends what is typed and not taken yet, of one line or of the sheet. A call whose answer was lost goes first, as it was and under its own id: the server may
   * have taken it, and its lines must not be counted a second time inside another call (C-5). One that is refused does not hold the other lines: its own wait for
   * the next save, with the refusal shown. True when everything was taken.
   */
  async function sendTyped(key?: string): Promise<boolean> {
    const wait = new Set<string>();
    for (const call of ids.unanswered(key)) {
      const got = await send(call);
      if (got === "lost") return false;
      if (got === "refused") call.lines.forEach((c) => wait.add(countKey(c.itemId, c.batchId ?? null)));
    }
    showRecorded(key);
    const left = countChunks(Object.fromEntries(Object.entries(typedNow()).filter(([k]) => (key === undefined || k === key) && !wait.has(k))), decimalsOf);
    if (Object.keys(left.problems).length) return false;
    const at = typed.current;
    for (const chunk of left.chunks) if ((await send(ids.call(chunk), at)) !== "taken") return false;
    return !wait.size;
  }

  /** The line's field was left, or Enter was pressed in it: what was typed is saved now, its moment is the moment of the count (T014). */
  function commitLine(key: string) {
    const text = texts[key];
    if (!editable || text === undefined || problems[key] || key.endsWith(":?") || sending[key] === text) return;
    if (isBlankCount(text)) {
      // in its turn: a save of the line on its way decides what the server holds
      void inTurn(async () => { if (typed.current[key] === text) await sendTyped(key); });
      return;
    }
    setSending((cur) => ({ ...cur, [key]: text }));
    void inTurn(async () => {
      // taken by an earlier save, or typed further since: that text saves itself when its field is left
      if (typed.current[key] !== text) return;
      setError(null);
      await sendTyped(key);
    }).finally(() => setSending((cur) => { const { [key]: mine, ...rest } = cur; return mine === text ? rest : cur; }));
  }

  /** The field someone is in is left, so its line is saved or its number shown again. */
  function leaveField() {
    for (const box of inputs.current.values()) if (box?.contains(document.activeElement)) (document.activeElement as HTMLElement).blur();
  }

  /** What is typed and not saved yet: a line whose save was refused or lost, or one still being typed. */
  async function save(): Promise<boolean> {
    leaveField();
    if (Object.keys(problems).length) return false;
    if (extra.some((l) => l.key.endsWith(":?"))) { setError(tc("problems.batch")); return false; }
    setPending(true);
    try {
      return await inTurn(async () => {
        if (Object.keys(countChunks(typedNow(), decimalsOf).problems).length) return false;
        let sent = true;
        if (unsentNow()) {
          setError(null);
          sent = await sendTyped();
          refresh();
        }
        // what was taken before a refusal is said beside it
        if (unsaid.current.size) notify.success(t("savedN", { count: unsaid.current.size }), { key: `${count.id}:lines` });
        unsaid.current.clear();
        return sent;
      });
    } finally {
      setPending(false);
    }
  }

  /** Sending for review needs every typed entry saved: a refused number (a comma, too many decimals) blocks it with its lines named (I-2). */
  function askSubmit() {
    setError(null);
    if (refused.length) { setError(t("submitBlocked", { items: refused.map((l) => l.item).join("، ") })); return; }
    if (extra.some((l) => l.key.endsWith(":?"))) { setError(tc("problems.batch")); return; }
    setChanged([]);
    setDialog("submit");
    // the dialog waits for what is not saved yet: its summary is confirmed only once the server has it
    if (unsentNow()) void settled();
  }

  /** Saves what is left; false, with the dialog closed and the reason on the sheet, while a line is still not known to be recorded. */
  async function settled(): Promise<boolean> {
    const saved = await save();
    // typed while the save was on its way (a slow save lets the dialog be closed): the count does not leave without it
    const left = unsentNow();
    if (saved && !left) return true;
    setDialog((cur) => (cur === "submit" ? null : cur));
    if (saved) setError(t("unsaved", { count: left }));
    return false;
  }

  /**
   * The only way a count goes to the review. `confirmed`: the counts the dialog summed up when it was confirmed. The saves may still bring something else (a lost
   * number that was cleared comes back): then nothing is sent, the dialog says which lines changed, and a new confirmation is needed (C-5). It holds the queue while
   * it sends, so no save of a line goes beside it.
   */
  async function sendSubmit(confirmed: Record<string, string | null>) {
    if (confirming.current) return;
    confirming.current = true;
    setChanged([]);
    try {
      if (!(await settled())) return;
      await inTurn(async () => {
        const left = unsentNow();
        if (left) { setDialog(null); setError(t("unsaved", { count: left })); return; }
        const other = changedCounts(confirmed, recordedNow());
        if (other.length) { setChanged(other); setDialog("submit"); return; }
        await step("submit", () => submitCountAction({ companyId, countId: count.id }));
      });
    } finally {
      confirming.current = false;
    }
  }

  /** Before posting, the review is read again: the tills to check are said before the confirmation, and if a difference changed the page shows the new ones. */
  async function askPost() {
    setError(null); setMoved(null);
    setReviewed(await readReview());
    setDialog("post");
  }

  /**
   * Reads the differences and the tills to check, and says in the dialog what is not as the page showed it. Returns what the dialog shows of them, to compare when
   * it is confirmed. What moved after the counting is left out: every sale changes it, and it changes nothing of what is posted.
   */
  async function readReview(): Promise<string | null> {
    const res = await countReviewAction({ companyId, countId: count.id }).catch(() => undefined);
    // the figures could not be read again now: say so; the post computes them under its locks anyway (m-g)
    if (!res?.ok) { setMoved(t("recheckFailed")); return null; }
    setCheckTills(res.data.warnings);
    const moves = expected ? res.data.lines.filter((p) => (expected[p.lineId] ?? null) !== p.diffQty).length : 0;
    if (moves) { setMoved(t("diffsChanged", { count: moves })); refresh(); }
    return JSON.stringify([res.data.lines.map((p) => [p.lineId, p.diffQty]), res.data.warnings]);
  }

  /** The only way a count is posted: what was confirmed is read once more, and if it is not the same any more the dialog shows it and asks again. */
  async function sendPost(confirmed: string | null) {
    if (confirming.current) return;
    confirming.current = true;
    setPending(true); setMoved(null);
    try {
      const now = await readReview();
      if (now !== confirmed) { setReviewed(now); if (now !== null) setMoved((cur) => cur ?? t("reviewChanged")); return; }
      await step("post", () => postCountAction({ companyId, countId: count.id }));
    } finally {
      confirming.current = false;
      setPending(false);
    }
  }

  async function step(kind: "submit" | "post" | "cancel", ask: () => ReturnType<typeof submitCountAction>) {
    setPending(true); setError(null);
    try {
      const res = await ask().catch(() => undefined);
      if (!res || !res.ok) { setError(docErrors(res, !res).form, res); return; }
      setDialog(null);
      const m = countStepMessage(kind, res.data as { alreadyDone?: boolean; adjusted?: number });
      notify.success(t(m.key, m.values), { key: count.id, doc: ofThisPage(count.id, count.number) });
      // the tills are said in full, the rest by their sentence
      const waiting = tillWarnings((res.data as { warnings?: unknown } | null)?.warnings);
      sayWarnings(res.data, res.warnings.filter((w) => !w.code.startsWith("TILL_")), ofThisPage(count.id, count.number), kind, {
        lines: waiting.map(tillText), action: waiting.some((w) => w.code !== "TILL_NOT_SYNCED") ? <FixLink fix={{ id: "posReview" }} /> : undefined,
      });
      if (kind === "post") setCheckTills([]);
      refresh();
    } finally {
      setPending(false);
    }
  }

  const stay = (e: { preventDefault: () => void }) => e.preventDefault();
  const problemOf = (l: SheetLine) => {
    // a malformed number is shown under its own field (QuantityInput); the line carries the server's answer
    return lineErrors[l.key];
  };

  return (
    <Stack>
      <LeaveGuard when={editable && unsaved > 0 && !pending && !settling} messages={ui.leave} />
      {count.status === "in_progress" ? (
        <Card>
          <Stack>
            <Heading>{t("entry")}</Heading>
            <Text>{t("entryIntro")}</Text>
            <Text variant="meta">{t("zeroHint")} {t("blind")}</Text>
            {editable ? <Alert tone="info">{t("saveEach")}</Alert> : null}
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
                        decimals={l.decimals} messages={ui.quantity} onCommit={() => commitLine(l.key)}
                        hint={sending[l.key] !== undefined ? t("lineSaving") : texts[l.key] !== undefined ? undefined : kept.includes(l.key) ? t("lineKept") : l.counted === null ? t("notCounted") : savedHere[l.key] !== undefined ? t("lineSaved") : undefined}
                        onChange={(v) => type(l.key, v)} />
                    </div>
                  ) : <Text variant="num" as="span">{l.counted === null ? t("notCounted") : `${fmtNum(l.counted)} ${l.unit}`}</Text>,
                },
              ]} />
            <ErrorAlert error={dialog ? null : error} refusal={refusal} />
            {editable ? (
              <StickyBar>
                {/* a press leaves the field only when it is released (`stay`), so nothing moves under it; and the cancel and the text that comes and goes have a row
                    of their own, so the cancel is never where another button was */}
                <Stack>
                  <Row>
                    <Button variant="primary" onMouseDown={stay} onClick={() => void save()} pending={pending} pendingLabel={t("saving")} disabled={unsaved === 0}>{t("save")}</Button>
                    {/* they wait for a save in flight: its result decides what is sent (minor 2) */}
                    <Button data-saves onMouseDown={stay} onClick={() => { leaveField(); askSubmit(); }} disabled={pending || settling}>{t("submit")}</Button>
                  </Row>
                  <Row>
                    <Button variant="danger" onMouseDown={stay} onClick={() => { leaveField(); setDialog("cancel"); }} disabled={pending || settling}>{t("cancel")}</Button>
                    {unsaved ? <Text variant="meta" as="span">{t("unsaved", { count: unsaved })}</Text> : null}
                  </Row>
                </Stack>
              </StickyBar>
            ) : null}
          </Stack>
        </Card>
      ) : null}
      {count.status === "submitted" && canPost ? <TillWarnings warnings={tillsNow} /> : null}
      {count.status === "submitted" && canPost ? (
        <Row>
          <Button variant="primary" pending={settling} onClick={() => void askPost()}>{t("post")}</Button>
          <Button variant="danger" disabled={settling} onClick={() => setDialog("cancel")}>{t("cancel")}</Button>
        </Row>
      ) : null}
      {count.status === "submitted" ? <ErrorAlert error={dialog ? null : error} refusal={refusal} /> : null}

      <ConfirmDialog open={dialog === "submit"} title={t("submitTitle")} onClose={() => setDialog(null)} onConfirm={() => void sendSubmit(onFields)} confirmLabel={t("submit")}
        cancelLabel={tc("back")} pending={pending} confirmDisabled={unsaved > 0} stall={{ message: ui.stalled }} notices={<ErrorAlert error={error} refusal={refusal} />}>
        {kept.length ? <Alert tone="warning">{t("keptItems", { items: all.filter((l) => kept.includes(l.key)).map((l) => l.item).join("، ") })}</Alert> : null}
        {changed.length ? <Alert tone="warning">{t("confirmAgain", { items: all.filter((l) => changed.includes(l.key)).map((l) => l.item).join("، ") })}</Alert> : null}
        <Text>{t("submitConfirm")}</Text>
        <Text>{unsaved > 0 ? t("submitWaiting") : t("progress", { counted: progress.counted, total: progress.total })}</Text>
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "post"} title={t("postTitle")} onClose={() => setDialog(null)} onConfirm={() => void sendPost(reviewed)} confirmLabel={t("post")}
        cancelLabel={tc("back")} pending={pending} stall={{ message: ui.stalled }} notices={<ErrorAlert error={error} refusal={refusal} />}>
        <TillWarnings warnings={tillsNow} />
        {moved ? <Alert tone="warning">{moved}</Alert> : null}
        <Text>{t("postConfirm")}</Text>
      </ConfirmDialog>
      <ConfirmDialog open={dialog === "cancel"} title={t("cancelTitle")} onClose={() => { setDialog(null); setReason(""); }} onConfirm={() => void step("cancel", () => cancelCountAction({ companyId, countId: count.id, reason }))}
        confirmLabel={t("cancel")} cancelLabel={tc("back")} tone="danger" pending={pending} notices={<ErrorAlert error={error} refusal={refusal} />}
        reason={{ label: t("cancelReason"), value: reason, onChange: setReason }}>
        <Text>{t("cancelConfirm")}</Text>
      </ConfirmDialog>
    </Stack>
  );
}
