"use client";

import { useLocale, useTranslations } from "next-intl";
import dynamic from "next/dynamic";
import { useEffect, useState, useSyncExternalStore } from "react";
import { Alert, PageState } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { CellInput, NumberInput, Select, TextInput } from "@/components/ui/inputs";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { FilterBar, PrintPreview, Row, Stack } from "@/components/ui/layout";
import { List, ListItem } from "@/components/ui/List";
import { SrOnly, Text } from "@/components/ui/text";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { labelBarcodeProblem, labelBarcodeValue } from "@/lib/inventory/barcode-encode";
import { LABEL_LAYOUTS, MAX_LABELS_PER_PRINT, clampSkip, expandLabels, labelsPerPage, normalizeOffset, pageCountFor, sheetMargins } from "@/lib/inventory/label-layout";
import { parseQuantity, quantityProblem } from "@/lib/money/numerals";
import { quantityMessage } from "@/components/ui/QuantityInput";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import type { LookupResult, PriceListRow } from "@/types/inventory";
import type { ActionResult } from "@/lib/actions/result";
import { fmtNum, nameOf } from "./format";
import { afterReprice, branchesFor, canPrint, labelSummaryKey, normalizeSigned, parseCount, repriceEntries } from "./labels-model";
import type { LabelEntry } from "./labels-model";
import { fetchLookup } from "./lookup-client";
import type { LabelData } from "@/components/ui/LabelSheet";
import { useErrorState } from "@/lib/hooks/useErrorState";

export type { LabelEntry } from "./labels-model";

// The print view (SVG barcodes, sheet geometry) is loaded when the page opens, not with the app's first load.
const LabelSheet = dynamic(() => import("@/components/ui/LabelSheet"), { ssr: false, loading: () => null });

const entriesOf = (result: LookupResult, locale: string): Omit<LabelEntry, "qty">[] =>
  result.items.flatMap((it) =>
    it.units.map((u) => ({
      itemUnitId: u.itemUnitId, code: it.code, name: nameOf(it, locale), unitName: u.nameAr, barcodes: u.barcodes,
      price: u.price && u.price.amount !== null ? u.price.amount : null,
    })),
  );

// The printer's own offset is kept per browser (every printer feeds paper a little differently).
const OFFSET_KEY = "mizan.labels.offset";
const OFFSET_EVENT = "mizan-labels-offset";
const subscribeOffset = (cb: () => void) => {
  window.addEventListener("storage", cb);
  window.addEventListener(OFFSET_EVENT, cb);
  return () => { window.removeEventListener("storage", cb); window.removeEventListener(OFFSET_EVENT, cb); };
};
const readOffset = () => { try { return window.localStorage.getItem(OFFSET_KEY) ?? ""; } catch { return ""; } };
function useStoredOffset(): [{ top: string; right: string }, (next: { top: string; right: string }) => void] {
  const raw = useSyncExternalStore(subscribeOffset, readOffset, () => "");
  let parsed = { top: "", right: "" };
  try { if (raw) parsed = { top: "", right: "", ...(JSON.parse(raw) as object) }; } catch { /* a corrupt value counts as empty */ }
  const set = (next: { top: string; right: string }) => {
    try { window.localStorage.setItem(OFFSET_KEY, JSON.stringify(next)); } catch { /* storage may be blocked: the offset then lasts until the page is closed */ }
    window.dispatchEvent(new Event(OFFSET_EVENT));
  };
  return [parsed, set];
}

type BranchOption = { id: string; nameAr: string; nameEn: string | null; isActive: boolean };

/**
 * Barcode labels: pick items and units with a quantity, choose the price list, the BRANCH whose prices are printed and the layout
 * (A4 sheet or label-printer roll), check the sheet and print. Prices come from the server (item_lookup: the branch's price when it
 * has one, else the list's, in pounds, with the rate applied for dollar items); the barcode is drawn here from the unit's barcode
 * (EAN-13) or its code (Code 128). The summary names the list and the branch the prices are for.
 */
export function LabelsPrint({ companyId, priceLists, branches, defaultBranchId, preview }: {
  companyId: string; priceLists: PriceListRow[]; branches: BranchOption[];
  /** The shell's current branch (?branch=, R42): the branch the prices start from. Absent or not offered: the first branch. */
  defaultBranchId?: string | null;
  preview?: { entries: LabelEntry[]; layoutId: string; found?: LookupResult; failed?: string; live?: boolean };
}) {
  const t = useTranslations("inventory.labels");
  const locale = useLocale();
  const { message } = useErrorMessages();
  const ui = useUiMessages();
  // R41a: the field error of a typed count (whole number) or offset (signed); null when it reads
  const countError = (text: string) => quantityMessage(quantityProblem(text, 0), ui.quantity, 0);
  const offsetError = (text: string) => quantityMessage(quantityProblem(text, undefined, true), ui.quantity);
  const lists = priceLists.filter((l) => l.isActive);
  const branchList = branchesFor(branches);
  const [listId, setListId] = useState(lists.find((l) => l.isDefault)?.id ?? lists[0]?.id ?? "");
  const [branchId, setBranchId] = useState((branchList.find((b) => b.id === defaultBranchId) ?? branchList[0])?.id ?? "");
  const [layoutId, setLayoutId] = useState(preview?.layoutId ?? "a4-3x8");
  const [skip, setSkip] = useState("0");
  const [entries, setEntries] = useState<LabelEntry[]>(preview?.entries ?? []);
  const [query, setQuery] = useState(preview?.found ? "SUG1" : "");
  const [found, setFound] = useState<ActionResult<LookupResult> | undefined>(preview?.found ? { ok: true, data: preview.found, warnings: [] } : undefined);
  const [busy, setBusy] = useState(false);
  const [failed, setFailed] = useErrorState<string | null>(preview?.failed ?? null);
  // the list and branch the labels' prices were last fetched for: Print needs the selection to match it (R2-3)
  const [pricedFor, setPricedFor] = useState({ listId, branchId });
  const [missing, setMissing] = useState(0);
  const [offsetText, setOffsetText] = useStoredOffset();

  const layout = LABEL_LAYOUTS[layoutId] ?? LABEL_LAYOUTS["a4-3x8"];
  const offset = normalizeOffset(offsetText);
  const listName = lists.find((l) => l.id === listId);
  const branch = branchList.find((b) => b.id === branchId);

  // the search: one request per pause in typing; an older request is cancelled and its answer never shown
  useEffect(() => {
    const q = query.trim();
    if (q === "" || preview) return;
    const ctl = new AbortController();
    const id = setTimeout(() => {
      fetchLookup(companyId, q, { branchId: branchId || undefined, listId, signal: ctl.signal }).then(setFound).catch(() => undefined);
    }, 250);
    return () => { clearTimeout(id); ctl.abort(); };
  }, [query, companyId, branchId, listId, preview]);

  function add(e: Omit<LabelEntry, "qty">) {
    setEntries((cur) => (cur.some((x) => x.itemUnitId === e.itemUnitId) ? cur : [...cur, { ...e, qty: "1" }]));
  }

  // another price list or branch: the old answers are dropped (they carry the old prices) and the chosen labels are priced again by the server
  async function reprice(next: { listId: string; branchId: string }) {
    const was = pricedFor;
    setListId(next.listId);
    setBranchId(next.branchId);
    setFound(undefined);
    setMissing(0);
    // a design preview has no lookup unless `live` (e2e then answers or fails the request); the real screen always asks the server
    if ((preview && !preview.live) || entries.length === 0) { setPricedFor(next); return; }
    setBusy(true);
    setFailed(null);
    let ok = false;
    try {
      const prices = new Map<string, string | null>();
      for (const code of new Set(entries.map((e) => e.code))) {
        const res = await fetchLookup(companyId, code, { branchId: next.branchId || undefined, listId: next.listId });
        if (!res.ok) { setFailed(message(res)); return; }
        for (const e of entriesOf(res.data, locale)) prices.set(e.itemUnitId, e.price);
      }
      // qty and remove are off while busy, so these entries are still the ones that were priced
      const r = repriceEntries(entries, prices);
      setEntries(r.entries);
      setMissing(r.missing.length);
      ok = true;
    } catch {
      setFailed(t("failedNetwork")); // no answer, a timeout, or an answer that is not JSON (a 5xx page)
    } finally {
      // on failure the selection goes back to what the labels are priced for; the error stays shown
      const after = afterReprice(was, next, ok);
      setListId(after.selected.listId);
      setBranchId(after.selected.branchId);
      setPricedFor(after.pricedFor);
      setBusy(false);
    }
  }

  const labels: LabelData[] = expandLabels(entries.map((e) => ({ ...e, qty: parseCount(e.qty) }))).map((e) => ({
    value: labelBarcodeValue(e), code: e.code, name: e.name, unitName: e.unitName, price: e.price === null ? null : fmtNum(e.price), currency: "SDG",
  }));
  const problems = entries.map((e) => ({ e, p: labelBarcodeProblem(labelBarcodeValue(e), layout) }));
  const undrawable = problems.filter((x) => x.p === "unencodable").map((x) => x.e);
  const dense = problems.filter((x) => x.p === "tooDense").map((x) => x.e);
  const total = labels.length;
  const skipParsed = parseQuantity(skip, { decimals: 0 });
  const skipN = clampSkip(layout, skipParsed.ok ? Number(skipParsed.value) || 0 : 0);
  const pageCount = pageCountFor(total, layout, skipN);
  const margins = sheetMargins(layout);
  const tight = layout.kind === "sheet" && Math.min(margins.top, margins.bottom) < 3;
  const pricedFrom = branch
    ? t("pricedFromBranch", { list: listName ? nameOf(listName, locale) : "—", branch: nameOf(branch, locale) })
    : t("pricedFromList", { list: listName ? nameOf(listName, locale) : "—" });

  return (
    <Stack gap="lg">
      <Card>
        <Stack noPrint>
          <TextInput label={t("search")} type="search" value={query} onChange={(e) => setQuery(e.target.value)} autoComplete="off" dir="auto" />
          {found && !found.ok ? <PageState tone="error">{message(found)}</PageState> : null}
          {found?.ok ? (
            found.data.items.length === 0 ? <Text>{t("none")}</Text> : (
              <List variant="results">
                {entriesOf(found.data, locale).map((e) => (
                  <ListItem key={e.itemUnitId}>
                    <Row>
                      <span>{e.name} — {e.unitName}</span>
                      <Text variant="code">{e.code}</Text>
                      <Button onClick={() => add(e)} disabled={busy || entries.some((x) => x.itemUnitId === e.itemUnitId)}>
                        {t("add")}<SrOnly> {e.name} {e.unitName}</SrOnly>
                      </Button>
                    </Row>
                  </ListItem>
                ))}
              </List>
            )
          ) : null}
        </Stack>
      </Card>

      <Card>
        <Stack noPrint>
          {/* m3-8: after a failure the selection is back on what the labels are priced for; the banner names it */}
          {failed ? (
            <PageState tone="error">
              {branch
                ? t("repriceFailed", { reason: failed, list: listName ? nameOf(listName, locale) : "—", branch: nameOf(branch, locale) })
                : t("repriceFailedList", { reason: failed, list: listName ? nameOf(listName, locale) : "—" })}
            </PageState>
          ) : null}
          {entries.length === 0 ? <Text>{t("empty")}</Text> : (
            <DataTable
              rows={entries}
              rowKey={(e) => e.itemUnitId}
              rowError={(e) => countError(e.qty)}
              errorSummary={ui.tableErrors}
              columns={[
                { key: "item", header: t("columns.item"), kind: "name", cell: (e) => <>{e.name} <Text variant="code">{e.code}</Text></> },
                { key: "unit", header: t("columns.unit"), cell: (e) => e.unitName },
                { key: "price", header: t("columns.price"), cell: (e) => (e.price === null ? t("noPrice") : <bdi dir="ltr">{fmtNum(e.price)} SDG</bdi>) },
                {
                  key: "qty", header: t("qty"),
                  cell: (e) => (
                    <CellInput label={`${t("qty")} — ${e.name} ${e.unitName}`} inputMode="numeric" value={e.qty} disabled={busy} invalid={countError(e.qty) !== undefined}
                      onChange={(ev) => setEntries((cur) => cur.map((x) => (x.itemUnitId === e.itemUnitId ? { ...x, qty: ev.target.value } : x)))} />
                  ),
                },
                {
                  key: "remove", header: t("remove"), kind: "actions",
                  cell: (e) => (
                    <Button variant="ghost" disabled={busy} onClick={() => setEntries((cur) => cur.filter((x) => x.itemUnitId !== e.itemUnitId))}>
                      {t("remove")}<SrOnly> {e.name} {e.unitName}</SrOnly>
                    </Button>
                  ),
                },
              ]}
            />
          )}
          {undrawable.length > 0 ? <Alert tone="warning">{t("undrawable", { items: undrawable.map((e) => e.name).join("، ") })}</Alert> : null}
          {dense.length > 0 ? <Alert tone="warning">{t("tooDense", { items: dense.map((e) => e.name).join("، ") })}</Alert> : null}
          {missing > 0 ? <Alert tone="warning">{t("repriceMissing", { count: missing })}</Alert> : null}
          <FilterBar>
            <SearchSelect label={t("priceList")} messages={ui.select} value={listId} onChange={(v) => reprice({ listId: v, branchId })} disabled={busy}
              options={lists.map((l) => ({ value: l.id, label: nameOf(l, locale) }))} />
            {branchList.length > 1 ? (
              <SearchSelect label={t("branch")} messages={ui.select} value={branchId} onChange={(v) => reprice({ listId, branchId: v })} disabled={busy}
                options={branchList.map((b) => ({ value: b.id, label: nameOf(b, locale) }))} />
            ) : null}
            <Select label={t("layout")} value={layoutId} onChange={(e) => setLayoutId(e.target.value)}
              options={Object.values(LABEL_LAYOUTS).map((l) => ({ value: l.id, label: t(`layouts.${l.id}`) }))} />
            {layout.kind === "sheet" ? (
              <NumberInput integer label={t("skip")} error={countError(skip)} value={skip} onChange={(e) => setSkip(e.target.value)} hint={t("skipHint", { max: labelsPerPage(layout) - 1 })} />
            ) : null}
          </FilterBar>
          {layout.kind === "sheet" ? (
            <FilterBar>
              <NumberInput label={t("offsetTop")} error={offsetError(offsetText.top)} value={offsetText.top} onChange={(e) => setOffsetText({ ...offsetText, top: normalizeSigned(e.target.value) })} hint={t("offsetHint")} />
              <NumberInput label={t("offsetRight")} error={offsetError(offsetText.right)} value={offsetText.right} onChange={(e) => setOffsetText({ ...offsetText, right: normalizeSigned(e.target.value) })} />
            </FilterBar>
          ) : null}
          {tight ? <Alert tone="info">{t("tightMargins", { top: margins.top })}</Alert> : null}
          <Text testId="label-summary">{t(labelSummaryKey(layout), { labels: total, pages: pageCount })}</Text>
          <Text variant="meta" testId="label-priced-from">{pricedFrom}</Text>
          {total >= MAX_LABELS_PER_PRINT ? <Alert tone="info">{t("capped", { max: MAX_LABELS_PER_PRINT })}</Alert> : null}
          <Row>
            <Button variant="primary" onClick={() => window.print()} disabled={!canPrint({ total, busy, selected: { listId, branchId }, pricedFor })}>{t("print")}</Button>
          </Row>
        </Stack>
      </Card>

      {total > 0 ? (
        <PrintPreview>
          <LabelSheet layout={layout} labels={labels} skip={skipN} offset={offset} printable />
        </PrintPreview>
      ) : null}
    </Stack>
  );
}
