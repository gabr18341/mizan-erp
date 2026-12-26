"use client";

import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useLocale, useTranslations } from "next-intl";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { useEffect, useRef, useState } from "react";
import { Amount } from "@/components/ui/Amount";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Field } from "@/components/ui/Field";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { useErrorMessages } from "@/lib/hooks/useErrorMessages";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { availableOf } from "@/lib/inventory/available";
import { categoryOptions } from "@/lib/inventory/category-tree";
import type { ActionResult } from "@/lib/actions/result";
import type { CategoryRow, CostLabels, ItemListRow, LookupResult, UnitRow } from "@/types/inventory";
import { PageState } from "@/components/ui/Alert";
import { enterTarget } from "./enter-target";
import { fmtNum, itemHref, nameOf } from "./format";
import { fetchLookup } from "./lookup-client";
import { ItemThumb } from "./ItemThumb";
import { LookupResults } from "./LookupResults";

export type ItemsListFilters = { category: string; kind: string; status: string; brand?: string };

/**
 * The items list: a quick search (name, code, barcode, or a scale label; answered by /api/inventory/lookup) above a keyset-paged
 * table with category / kind / status filters. The cost columns exist only when the page was read for a member who may see cost
 * (`costVisible`): otherwise they are not rendered at all.
 */
export function ItemsList({
  companyId, rows, costVisible, costLabels, nextHref, firstHref, filters, categories, units, canManage, branchId, baseHref, preview, onHandScope, currentBranch = null, brands = [],
}: {
  companyId: string;
  rows: ItemListRow[];
  costVisible: boolean;
  /** Only for a member who may see cost (read on the server; see CostLabels). */
  costLabels?: CostLabels;
  nextHref: string | null;
  /** Set on every page after the first: the same filters from the start. */
  firstHref: string | null;
  filters: ItemsListFilters;
  categories: CategoryRow[];
  units: UnitRow[];
  canManage: boolean;
  branchId?: string;
  baseHref: string;
  /** Design preview only: the search box starts with this text and this answer (no request is made). */
  preview?: { query: string; result: LookupResult };
  /** T007 Task 6: what «الرصيد» covers, labelled as the inventory reports label their scope (a branch, «كل فروعك», the company). */
  onHandScope?: string;
  /** The shell's current branch (R42): carried by the item links and the filters, so the quantities keep their scope. */
  currentBranch?: string | null;
  /** T009: the brands in use; none = no such filter. */
  brands?: string[];
}) {
  const t = useTranslations("inventory.items");
  // T012: something of this page is sold and not delivered: the balance is then said in three figures
  const held = rows.some((r) => r.reserved !== undefined && r.reserved !== "0");
  const l = useTranslations("inventory.lookup");
  const locale = useLocale();
  const ui = useUiMessages();
  const router = useRouter();
  /** the picture column's boxes only when some item of the page has a picture */
  const pictures = rows.some((r) => r.thumbPath);
  const showCost = costVisible && costLabels !== undefined;
  const [query, setQuery] = useState(preview?.query ?? "");
  const [debounced, setDebounced] = useState(preview?.query ?? "");
  useEffect(() => {
    const id = setTimeout(() => setDebounced(query.trim()), 250);
    return () => clearTimeout(id);
  }, [query]);

  const queryClient = useQueryClient();
  const { message } = useErrorMessages();
  const latestQuery = useRef("");
  const lookupKey = (q: string) => ["inventory", "lookup", companyId, branchId ?? "", q];
  const lookupFn = (q: string) => ({ signal }: { signal?: AbortSignal }) => fetchLookup(companyId, q, { branchId, signal });
  // a new key cancels the request of the old one (the signal), and its answer is never shown for the new text
  const lookup = useQuery({ queryKey: lookupKey(debounced), enabled: debounced !== "" && !preview, queryFn: lookupFn(debounced) });
  const answer: ActionResult<LookupResult> | undefined = preview && debounced !== "" ? { ok: true, data: preview.result, warnings: [] } : lookup.data;
  const catName = new Map(categories.map((c) => [c.id, nameOf(c, locale)]));
  const unitName = new Map(units.map((u) => [u.id, nameOf(u, locale)]));

  function go(next: Partial<ItemsListFilters>) {
    const f = { ...filters, ...next };
    const sp = new URLSearchParams();
    if (f.category) sp.set("category", f.category);
    if (f.kind) sp.set("kind", f.kind);
    if (f.brand) sp.set("brand", f.brand);
    if (f.status && f.status !== "active") sp.set("status", f.status);
    router.push(hrefWithBranch(`${baseHref}${sp.size ? `?${sp}` : ""}`, currentBranch));
  }

  async function onEnter(e: React.KeyboardEvent<HTMLInputElement>) {
    if (e.key !== "Enter") return;
    e.preventDefault();
    const q = query.trim();
    if (q === "") return;
    // a scanner types the code and presses Enter at once: ask for exactly this text now (not the debounced one) and open the item
    // only if the box still holds it when the answer arrives
    const res = preview
      ? ({ ok: true, data: preview.result, warnings: [] } as ActionResult<LookupResult>)
      : await queryClient.fetchQuery({ queryKey: lookupKey(q), queryFn: lookupFn(q), staleTime: 5_000 }).catch(() => undefined);
    if (latestQuery.current !== q) return;
    const id = enterTarget(q, res?.ok ? { query: q, items: res.data.items } : undefined);
    if (id) router.push(hrefWithBranch(itemHref(companyId, id), currentBranch));
  }

  const searching = debounced !== "";
  return (
    <div className="mz-stack mz-stack--lg">
      <div className="mz-row">
        <div style={{ flex: "1 1 280px" }}>
          <Field label={t("search")} type="search" value={query} onChange={(e) => { latestQuery.current = e.target.value.trim(); setQuery(e.target.value); }} onKeyDown={onEnter} autoComplete="off" dir="auto" />
        </div>
        {canManage ? (
          <>
            <Button variant="primary" href={hrefWithBranch(`/${companyId}/inventory/items/new`, currentBranch)}>{t("add")}</Button>
            <Button href={hrefWithBranch(`/${companyId}/inventory/items/import`, currentBranch)}>{t("import")}</Button>
          </>
        ) : null}
        <Button href={hrefWithBranch(`/${companyId}/inventory/labels`, currentBranch)}>{t("labels")}</Button>
      </div>

      {searching ? (
        <Card>
          <div className="mz-stack">
            <div className="mz-row">
              <h2 className="mz-h-feature">{l("title")}</h2>
              <Button variant="ghost" onClick={() => setQuery("")}>{l("clear")}</Button>
            </div>
            {!answer && lookup.isError ? <PageState tone="error">{l("failed")}</PageState> : null}
            {!answer && !lookup.isError ? <p className="mz-body">{l("searching")}</p> : null}
            {answer && !answer.ok ? <PageState tone="error">{message(answer)}</PageState> : null}
            {answer?.ok ? <LookupResults companyId={companyId} result={answer.data} currentBranch={currentBranch} /> : null}
          </div>
        </Card>
      ) : (
        <>
          <div className="mz-filters">
            <SearchSelect label={t("filters.category")} messages={ui.select} value={filters.category} onChange={(v) => go({ category: v })}
              placeholder={t("filters.allCategories")} clearable options={categoryOptions(categories, locale)} />
            <Field as="select" label={t("filters.kind")} value={filters.kind} onChange={(e) => go({ kind: e.target.value })}>
              <option value="">{t("filters.allKinds")}</option>
              <option value="stock">{t("kind.stock")}</option>
              <option value="service">{t("kind.service")}</option>
            </Field>
            {brands.length > 0 || filters.brand ? (
              <SearchSelect label={t("filters.brand")} messages={ui.select} value={filters.brand ?? ""} onChange={(v) => go({ brand: v })} placeholder={t("filters.allBrands")} clearable
                options={[...new Set([...(filters.brand ? [filters.brand] : []), ...brands])].map((b) => ({ value: b, label: b }))} />
            ) : null}
            <Field as="select" label={t("filters.status")} value={filters.status} onChange={(e) => go({ status: e.target.value })}>
              <option value="active">{t("status.active")}</option>
              <option value="inactive">{t("status.inactive")}</option>
              <option value="all">{t("status.all")}</option>
            </Field>
          </div>

          <Card>
            {rows.length === 0 ? (
              <div className="mz-stack">
                <p className="mz-body">{t("empty")}</p>
                {canManage ? <div className="mz-row"><Button variant="primary" href={hrefWithBranch(`/${companyId}/inventory/items/new`, currentBranch)}>{t("add")}</Button><Button href={hrefWithBranch(`/${companyId}/inventory/items/import`, currentBranch)}>{t("import")}</Button></div> : null}
              </div>
            ) : (
              <div className="mz-table-wrap">
                <table className="mz-table mz-table--dense mz-table--cards">
                  <thead>
                    <tr>
                      <th scope="col">{t("columns.code")}</th>
                      <th scope="col">{t("columns.name")}</th>
                      <th scope="col">{t("columns.category")}</th>
                      <th scope="col">{t("columns.unit")}</th>
                      <th scope="col" className="mz-num">{t("columns.onHand")}</th>
                      {held ? <th scope="col" className="mz-num">{t("columns.reserved")}</th> : null}
                      {held ? <th scope="col" className="mz-num">{t("columns.available")}</th> : null}
                      <th scope="col" className="mz-num">{t("columns.price")}</th>
                      {showCost ? <th scope="col" className="mz-num">{costLabels.avgColumn}</th> : null}
                      {showCost ? <th scope="col" className="mz-num">{costLabels.lastColumn}</th> : null}
                      <th scope="col">{t("columns.status")}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {rows.map((r) => (
                      <tr key={r.id} className={r.isActive ? "" : "is-inactive"}>
                        <td data-label={t("columns.code")}><span className="mz-code">{r.code}</span></td>
                        <td className="mz-col-name">
                          <span className="mz-thumb-name">
                            {pictures ? <ItemThumb companyId={companyId} path={r.thumbPath} /> : null}
                            <Link className="mz-link" href={hrefWithBranch(itemHref(companyId, r.id), currentBranch)}>{nameOf(r, locale)}</Link>
                          </span>
                          {r.brand ? <> <span className="mz-meta">{r.brand}</span></> : null}
                          {r.isSellable === false ? <> <span className="mz-tag">{t("notSellable")}</span></> : null}
                          {r.isPurchasable === false ? <> <span className="mz-tag">{t("notPurchasable")}</span></> : null}
                          {r.isWeighed ? <> <span className="mz-tag">{t("weighed")}</span></> : null}
                          {r.trackBatches ? <> <span className="mz-tag">{t("batches")}</span></> : null}
                        </td>
                        <td data-label={t("columns.category")}>{r.categoryId ? catName.get(r.categoryId) ?? "—" : "—"}</td>
                        <td data-label={t("columns.unit")}>{unitName.get(r.baseUnitId) ?? "—"}</td>
                        <td data-label={t("columns.onHand")} className="mz-num" data-testid="item-on-hand">
                          {r.onHand === null ? "—" : <>{fmtNum(r.onHand)} {unitName.get(r.baseUnitId) ?? ""}</>}
                        </td>
                        {held ? <td data-label={t("columns.reserved")} className="mz-num" data-testid="item-reserved">{r.onHand === null ? "—" : fmtNum(r.reserved ?? "0")}</td> : null}
                        {held ? <td data-label={t("columns.available")} className="mz-num" data-testid="item-available">{r.onHand === null ? "—" : fmtNum(availableOf(r.onHand, r.reserved))}</td> : null}
                        <td data-label={t("columns.price")} className="mz-num">
                          {r.basePrice !== null ? <Amount value={fmtNum(r.basePrice)} currency={r.priceCurrency} /> : "—"}
                        </td>
                        {showCost ? (
                          <td data-label={costLabels.avgColumn} className="mz-num">{r.cost ? <Amount value={fmtNum(r.cost.avg)} currency="SDG" /> : "—"}</td>
                        ) : null}
                        {showCost ? (
                          <td data-label={costLabels.lastColumn} className="mz-num">{r.cost?.last ? <Amount value={fmtNum(r.cost.last)} currency="SDG" /> : "—"}</td>
                        ) : null}
                        <td data-label={t("columns.status")}>
                          <StatusBadge tone={r.isActive ? "posted" : "cancelled"}>{r.isActive ? t("status.active") : t("status.inactive")}</StatusBadge>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </Card>
          {onHandScope && rows.length > 0 ? <p className="mz-meta" data-testid="on-hand-scope">{t("onHandScope", { scope: onHandScope })}</p> : null}
          <div className="mz-row">
            {firstHref ? <Link className="mz-link mz-link--tap" href={firstHref}>{t("first")}</Link> : null}
            {nextHref ? <Link className="mz-link mz-link--tap" href={nextHref}>{t("next")}</Link> : null}
          </div>
        </>
      )}
    </div>
  );
}
