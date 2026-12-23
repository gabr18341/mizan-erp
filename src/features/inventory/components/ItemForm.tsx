"use client";

import { RecordedBefore } from "@/components/ui/RecordedBefore";
import { replayed, useCreateOnce } from "@/lib/hooks/useCreateOnce";
import { FreshForm, useFormCreated } from "@/components/ui/FreshForm";
import { useLocale, useTranslations } from "next-intl";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { useMemo, useState } from "react";
import type { FormEvent } from "react";
import { Amount } from "@/components/ui/Amount";
import { FixLink } from "@/components/ui/FixLink";
import { Banner } from "@/components/ui/Banner";
import { SavedBefore } from "@/components/ui/SavedBefore";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { Field } from "@/components/ui/Field";
import { SearchSelect } from "@/components/ui/SearchSelect";
import { carryReturn } from "@/lib/nav/carry-return";
import { useActionForm } from "@/lib/hooks/useActionForm";
import { useUiMessages } from "@/lib/hooks/useUiMessages";
import { categoryOptions } from "@/lib/inventory/category-tree";
import type { CategoryRow, CostLabels, Currency, ItemDetail, PriceListRow, SupplierOption, TaxOption, UnitRow } from "@/types/inventory";
import { generateBarcodeAction, saveItemAction, setBranchPriceAction } from "../actions";
import { fmtNum, nameOf } from "./format";
import {
  buildItemInput, emptyForm, formFromDetail, fractionalFactorKeys, newUnitKey, priceErrorKeys, priceKey, amountsOfOldBase, pricesBelowMin, pricesEditable, setBaseUnit, unitFactorProblems,
} from "./item-form-model";
import type { ItemFormState } from "./item-form-model";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";

type Branch = { id: string; nameAr: string; nameEn: string | null };
export type SdgPrices = { prices: Record<string, { amount: string | null; source: "branch" | "list" }>; warnings: { code: string }[] };

/**
 * One page for an item: basics, units with factors and barcodes, prices per price list and unit, branch prices, and (only for a member
 * who may see cost) the cost. Everything is a request to item_upsert / barcode_generate / branch_price_set; the RPC decides every rule
 * and its answer is shown next to the field it concerns. For a member without inventory.items.manage the same page is read-only.
 */
function ItemFormBody({
  companyId, detail, categories, units, priceLists, taxes, branches, canManage, canPrices, costVisible, costLabels, sdg, justSaved, brands = [], suppliers = [],
}: {
  companyId: string;
  /** null: a new item. */
  detail: ItemDetail | null;
  categories: CategoryRow[];
  units: UnitRow[];
  priceLists: PriceListRow[];
  taxes: TaxOption[];
  branches: Branch[];
  canManage: boolean;
  canPrices: boolean;
  costVisible: boolean;
  /** Only for a member who may see cost (read on the server; see CostLabels). */
  costLabels?: CostLabels;
  sdg?: SdgPrices;
  justSaved?: boolean | "again";
  /** T009: the brands written before (suggestions), and the suppliers to prefer one of (none = the reader may not see suppliers: no such field). */
  brands?: string[];
  suppliers?: SupplierOption[];
}) {
  const keepBranch = useKeepBranch();
  const t = useTranslations("inventory.item");
  const c = useTranslations("common");
  const te = useTranslations("errors");
  const locale = useLocale();
  const ui = useUiMessages();
  const router = useRouter();
  const form = useActionForm(saveItemAction);
  const created = useFormCreated();
  const once = useCreateOnce();
  /** the units whose barcode was asked for with no answer: the barcode made then is given back, not a second one */
  const genOnce = useCreateOnce();
  const gen = useActionForm(generateBarcodeAction);

  const activeUnits = units.filter((u) => u.isActive);
  const defaultUnit = activeUnits.find((u) => u.nameAr === "حبة") ?? activeUnits[0];
  const original = useMemo(() => (detail ? formFromDetail(detail) : null), [detail]);
  const [f, setF] = useState<ItemFormState>(() => original ?? emptyForm(defaultUnit?.id ?? ""));
  const [barcodeDraft, setBarcodeDraft] = useState<Record<string, string>>({});
  const [saved, setSaved] = useState<boolean | "again">(justSaved ?? false);
  const [genError, setGenError] = useState<string | null>(null);
  const [factorsBlocked, setFactorsBlocked] = useState(false);
  // after a successful save the form takes the saved item (new unit rows get their ids, so "generate" works at once)
  const [seen, setSeen] = useState(detail);
  const [reseed, setReseed] = useState(false);
  if (reseed && detail !== seen) {
    setSeen(detail);
    setReseed(false);
    if (detail) setF(formFromDetail(detail));
  }

  const unitById = new Map(units.map((u) => [u.id, u]));
  const unitLabel = (id: string) => (unitById.get(id) ? nameOf(unitById.get(id)!, locale) : "—");
  const lists = priceLists.filter((l) => l.isActive || detail?.prices.some((p) => p.priceListId === l.id));
  const editing = detail !== null;
  const baseName = unitLabel(f.baseUnitId);
  const set = <K extends keyof ItemFormState>(key: K, value: ItemFormState[K]) => { setSaved(false); setF((s) => ({ ...s, [key]: value })); };
  const err = (...keys: string[]) => keys.map((k) => form.fields[k]).find(Boolean);
  // R52: a fractional factor on a whole-only base unit, said at the factor as it is typed (the server refuses it the same way)
  const fractional = new Set(fractionalFactorKeys(f, units));

  function addBarcode(key: string) {
    const v = (barcodeDraft[key] ?? "").trim();
    if (!v) return;
    setSaved(false);
    setF((s) => ({ ...s, units: s.units.map((u) => (u.key === key && !u.barcodes.includes(v) ? { ...u, barcodes: [...u.barcodes, v] } : u)) }));
    setBarcodeDraft((d) => ({ ...d, [key]: "" }));
  }
  function removeBarcode(key: string, code: string) {
    setSaved(false);
    setF((s) => ({ ...s, units: s.units.map((u) => (u.key === key ? { ...u, barcodes: u.barcodes.filter((b) => b !== code) } : u)) }));
  }
  async function generate(key: string, itemUnitId: string) {
    setGenError(null);
    const res = await gen.submit(genOnce.send({ companyId, itemUnitId }, itemUnitId));
    genOnce.refused(res, itemUnitId);
    if (res?.ok && typeof res.data === "string") {
      const code = res.data;
      // barcode_generate stores the barcode on the unit already; the list shows it and the next save keeps it
      setF((s) => ({ ...s, units: s.units.map((u) => (u.key === key && !u.barcodes.includes(code) ? { ...u, barcodes: [...u.barcodes, code] } : u)) }));
    } else setGenError(res ? "x" : "network");
  }
  function addUnit() {
    const used = new Set(f.units.map((u) => u.unitId));
    const next = activeUnits.find((u) => !used.has(u.id));
    setF((s) => ({ ...s, units: [...s.units, { key: newUnitKey(), unitId: next?.id ?? "", factor: "", barcodes: [] }] }));
  }
  function changeCurrency(cur: Currency) {
    setSaved(false);
    // the RPC wants every price re-entered in the new currency (it refuses the same numbers): start the cells empty
    setF((s) => {
      // T009: the lowest price is in the price currency too: 30 pounds are never 30 dollars
      if (!original || !detail?.prices.length) return { ...s, priceCurrency: cur, minSalePrice: original && cur === original.priceCurrency ? original.minSalePrice : "" };
      return { ...s, priceCurrency: cur, prices: cur === original.priceCurrency ? original.prices : {}, minSalePrice: cur === original.priceCurrency ? original.minSalePrice : "" };
    });
  }

  async function onSubmit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    // after a base-unit change every other unit's factor is asked again: nothing is sent until each is given
    if (unitFactorProblems(f).length > 0) { setFactorsBlocked(true); return; }
    if (fractional.size > 0) return;
    setFactorsBlocked(false);
    const input = buildItemInput(companyId, f, original);
    const res = await form.submit(editing ? input : once.send(input));
    if (!editing) once.refused(res);
    if (res?.ok) {
      const id = (res.data as { id?: string } | null)?.id;
      if (!editing && id) {
        created(); // a new item exists: «صنف جديد» opens empty next time, not on this item's code and units (T7-F)
        router.push(keepBranch(carryReturn(`/${companyId}/inventory/items/${id}?saved=${replayed(res) ? "again" : "1"}`, window.location.search)));
      } else { setSaved(true); setReseed(true); router.refresh(); }
    }
  }

  // IN_USE answers about a field (base unit, batch tracking, kind after stock moves) are shown at that field, not only on top
  const inUse = form.result && !form.result.ok && form.result.code === "IN_USE" ? (form.result.detail as { field?: string } | undefined) : undefined;
  const inUseAt = (field: string) => (inUse?.field === field ? form.error ?? undefined : undefined);
  const topError = inUse?.field && ["base_unit_id", "track_batches", "kind"].includes(inUse.field) ? null : form.error;
  const priceEdit = pricesEditable(canManage, canPrices);
  const badCells = priceErrorKeys(f, form.fields);
  const lowPrices = pricesBelowMin(f).length > 0;
  /** the units a sale or a purchase line may start in; the base unit is «no default» */
  const defaultUnits = f.units.filter((u) => u.unitId !== "" && u.unitId !== f.baseUnitId);
  const unitChoice = (id: string) => (defaultUnits.some((u) => u.unitId === id) ? id : "");

  const currencyChanged = editing && !!detail?.prices.length && f.priceCurrency !== original?.priceCurrency;
  const catOptions = categoryOptions(categories.filter((x) => x.isActive || x.id === f.categoryId), locale);
  const scaleHint = f.isWeighed ? t("scaleHint") : undefined;
  const sdgFor = (listId: string, unitId: string) => {
    const itemUnitId = detail?.units.find((u) => u.unitId === unitId)?.itemUnitId;
    return itemUnitId ? sdg?.prices[`${listId}|${itemUnitId}`] : undefined;
  };
  const showSdg = editing && detail!.priceCurrency === "USD" && f.priceCurrency === "USD";

  return (
    <>
    <form onSubmit={onSubmit} className="mz-stack mz-stack--lg" noValidate>
      {saved === "again" ? <SavedBefore /> : saved ? <Banner tone="info">{t("saved")}</Banner> : null}
      {editing ? null : <RecordedBefore answer={once.earlierOf()} open={(id) => `/${companyId}/inventory/items/${id}`} />}
      {topError && (editing || !once.earlierOf()) ? <Banner tone="error">{topError}</Banner> : null}
      {!canManage ? <Banner tone="info">{t("readOnly")}</Banner> : null}

      <fieldset disabled={!canManage} style={{ border: 0, padding: 0, margin: 0, minWidth: 0 }} className="mz-stack mz-stack--lg">
        <Card>
          <div className="mz-stack">
            <h2 className="mz-h-feature">{t("basics")}</h2>
            <div className="mz-grid-2">
              <Field label={t("code")} value={f.code} onChange={(e) => set("code", e.target.value)} dir="ltr" required error={err("code")} maxLength={60} />
              <Field label={t("nameAr")} value={f.nameAr} onChange={(e) => set("nameAr", e.target.value)} required error={err("nameAr")} maxLength={200} />
              <Field label={t("nameEn")} value={f.nameEn} onChange={(e) => set("nameEn", e.target.value)} dir="ltr" error={err("nameEn")} maxLength={200} />
              <SearchSelect label={t("category")} messages={ui.select} value={f.categoryId} onChange={(v) => set("categoryId", v)} error={err("categoryId")}
                placeholder={t("noCategory")} clearable options={catOptions} disabled={!canManage} />
              <Field as="select" label={t("tax")} value={f.taxId} onChange={(e) => set("taxId", e.target.value)} error={err("taxId")}>
                <option value="">{t("noTax")}</option>
                {taxes.filter((x) => x.isActive || x.id === f.taxId).map((x) => <option key={x.id} value={x.id}>{`${x.nameAr} (${fmtNum(x.rate)}%)`}</option>)}
              </Field>
              <Field label={t("minStock")} value={f.minStock} onChange={(e) => set("minStock", e.target.value)} inputMode="decimal" dir="ltr" error={err("minStock")} hint={t("minStockHint", { unit: baseName })} />
              <Field label={t("expiryAlertDays")} value={f.expiryAlertDays} onChange={(e) => set("expiryAlertDays", e.target.value)} inputMode="numeric" dir="ltr" error={err("expiryAlertDays")} />
            </div>
            <fieldset className="mz-field" style={{ border: 0, padding: 0, margin: 0 }}>
              <legend className="mz-field__label">{t("kind")}</legend>
              <div className="mz-seg">
                <label><input type="radio" name="kind" checked={f.kind === "stock"} onChange={() => set("kind", "stock")} />{t("kindStock")}</label>
                <label><input type="radio" name="kind" checked={f.kind === "service"} onChange={() => setF((s) => ({ ...s, kind: "service", trackBatches: false }))} />{t("kindService")}</label>
              </div>
              {err("kind") ? <span className="mz-field__hint" role="alert">{err("kind")}</span> : null}
              {inUseAt("kind") ? <span className="mz-field__hint" role="alert">{inUseAt("kind")}</span> : null}
            </fieldset>
            <label className="mz-check">
              <input type="checkbox" checked={f.trackBatches} disabled={f.kind === "service"} onChange={(e) => set("trackBatches", e.target.checked)} />
              <span>{t("trackBatches")}</span>
            </label>
            {err("trackBatches") ?? inUseAt("track_batches") ? <span className="mz-field__hint" role="alert">{err("trackBatches") ?? inUseAt("track_batches")}</span> : null}
            <label className="mz-check">
              <input type="checkbox" checked={f.isWeighed} onChange={(e) => set("isWeighed", e.target.checked)} />
              <span>{t("isWeighed")}</span>
            </label>
            {f.isWeighed ? (
              <Field label={t("scaleCode")} value={f.scaleCode} onChange={(e) => set("scaleCode", e.target.value)} inputMode="numeric" dir="ltr" error={err("scaleCode")} hint={scaleHint} />
            ) : null}
            {editing ? (
              <label className="mz-check">
                <input type="checkbox" checked={f.isActive} onChange={(e) => set("isActive", e.target.checked)} />
                <span>{t("isActive")}</span>
              </label>
            ) : null}
          </div>
        </Card>

        <Card>
          <div className="mz-stack">
            <h2 className="mz-h-feature">{t("units")}</h2>
            <p className="mz-body">{t("unitsIntro")}</p>
            <Field as="select" label={t("baseUnit")} value={f.baseUnitId} onChange={(e) => { setSaved(false); setFactorsBlocked(false); setF((s) => setBaseUnit(s, e.target.value, original)); }}
              error={err("baseUnitId") ?? inUseAt("base_unit_id")} hint={original && f.baseUnitId !== original.baseUnitId
                ? `${t("baseSwitchNote")}${amountsOfOldBase(f, original).length > 0 ? ` ${t("baseAmountsNote", { unit: unitLabel(original.baseUnitId) })}` : ""}` : undefined}>
              {activeUnits.concat(units.filter((u) => !u.isActive && u.id === f.baseUnitId)).map((u) => <option key={u.id} value={u.id}>{nameOf(u, locale)}</option>)}
            </Field>
            {err("units") ? <Banner tone="error">{err("units")}</Banner> : null}
            {f.units.map((u, i) => {
              const n = i + 1;
              const factorErr = err(`units[${i}].factor`, `units.${i}.factor`) ?? (fractional.has(u.key) ? te("fieldAt.units.factor.fraction_base") : undefined)
                ?? (factorsBlocked && u.factor.trim() === "" ? t("factorPending") : undefined);
              const unitErr = err(`units[${i}].unitId`, `units[${i}].unit_id`, `units.${i}.unitId`);
              return (
                <div className="mz-unit-box" key={u.key}>
                  <div className="mz-row">
                    <strong>{i === 0 ? t("baseRow", { n, unit: unitLabel(u.unitId) }) : t("unitRow", { n })}</strong>
                    {i > 0 ? (
                      <Button variant="ghost" onClick={() => { setSaved(false); setF((s) => ({ ...s, units: s.units.filter((x) => x.key !== u.key) })); }}>
                        {t("removeUnit", { n })}
                      </Button>
                    ) : null}
                  </div>
                  {i > 0 ? (
                    <div className="mz-grid-2">
                      <Field as="select" label={t("unitN", { n })} value={u.unitId} error={unitErr}
                        onChange={(e) => { setSaved(false); setF((s) => ({ ...s, units: s.units.map((x) => (x.key === u.key ? { ...x, unitId: e.target.value } : x)) })); }}>
                        <option value="">{t("chooseUnit")}</option>
                        {activeUnits.filter((x) => x.id !== f.baseUnitId && (x.id === u.unitId || !f.units.some((y) => y.unitId === x.id))).map((x) => (
                          <option key={x.id} value={x.id}>{nameOf(x, locale)}</option>
                        ))}
                      </Field>
                      <Field label={t("factorN", { n })} value={u.factor} inputMode="decimal" dir="ltr" error={factorErr}
                        hint={u.unitId && u.factor ? t("factorHint", { unit: unitLabel(u.unitId), factor: u.factor, base: baseName }) : t("factorBlank", { base: baseName })}
                        onChange={(e) => { setSaved(false); setF((s) => ({ ...s, units: s.units.map((x) => (x.key === u.key ? { ...x, factor: e.target.value, suggested: undefined } : x)) })); }} />
                      {u.suggested && u.factor === "" ? (
                        <div className="mz-row">
                          <span className="mz-meta">{t("factorSuggest", { value: u.suggested })}</span>
                          <Button variant="ghost" onClick={() => { setSaved(false); setF((s) => ({ ...s, units: s.units.map((x) => (x.key === u.key ? { ...x, factor: u.suggested ?? "", suggested: undefined } : x)) })); }}>
                            {t("factorApply")}<span className="mz-sr"> {unitLabel(u.unitId)}</span>
                          </Button>
                        </div>
                      ) : null}
                    </div>
                  ) : null}
                  <div className="mz-stack">
                    <span className="mz-field__label">{t("barcodes")}</span>
                    {u.barcodes.length ? (
                      <ul className="mz-chips">
                        {u.barcodes.map((b, j) => (
                          <li className="mz-chip" key={b}>
                            <bdi dir="ltr">{b}</bdi>
                            <button type="button" aria-label={t("removeBarcode", { code: b })} onClick={() => removeBarcode(u.key, b)}>×</button>
                            {err(`units[${i}].barcodes[${j}]`) ? <span className="mz-field__hint" role="alert">{err(`units[${i}].barcodes[${j}]`)}</span> : null}
                          </li>
                        ))}
                      </ul>
                    ) : <p className="mz-meta">{t("noBarcodes")}</p>}
                    {err(`units[${i}].barcodes`) ? <span className="mz-field__hint" role="alert">{err(`units[${i}].barcodes`)}</span> : null}
                    <div className="mz-row">
                      <div style={{ flex: "1 1 200px" }}>
                        <Field label={t("newBarcode", { n })} value={barcodeDraft[u.key] ?? ""} dir="ltr" inputMode="text" autoComplete="off"
                          onChange={(e) => setBarcodeDraft((d) => ({ ...d, [u.key]: e.target.value }))}
                          onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); addBarcode(u.key); } }} />
                      </div>
                      <Button onClick={() => addBarcode(u.key)}>{t("addBarcode", { n })}</Button>
                      <Button onClick={() => (u.itemUnitId ? generate(u.key, u.itemUnitId) : undefined)} disabled={!u.itemUnitId || gen.pending}
                        title={u.itemUnitId ? undefined : t("generateAfterSave")}>
                        {t("generate", { n })}
                      </Button>
                    </div>
                    {!u.itemUnitId ? <span className="mz-field__hint">{t("generateAfterSave")}</span> : null}
                  </div>
                </div>
              );
            })}
            {genError ? <Banner tone="error">{genError === "network" ? t("generateNetwork") : t("generateFailed")}</Banner> : null}
            <div><Button onClick={addUnit} disabled={f.units.length >= activeUnits.length}>{t("addUnit")}</Button></div>
          </div>
        </Card>

        <Card>
          <div className="mz-stack">
            <h2 className="mz-h-feature">{t("more.title")}</h2>
            <p className="mz-body">{t("more.intro")}</p>
            <label className="mz-check">
              <input type="checkbox" checked={f.isSellable} onChange={(e) => set("isSellable", e.target.checked)} />
              <span>{t("more.isSellable")}</span>
            </label>
            {f.isSellable ? null : <p className="mz-meta">{t("more.notSellable")}</p>}
            <label className="mz-check">
              <input type="checkbox" checked={f.isPurchasable} onChange={(e) => set("isPurchasable", e.target.checked)} />
              <span>{t("more.isPurchasable")}</span>
            </label>
            {f.isPurchasable ? null : <p className="mz-meta">{t("more.notPurchasable")}</p>}
            <div className="mz-grid-2">
              {(["saleUnitId", "purchaseUnitId"] as const).map((k) => (
                <Field as="select" key={k} label={t(`more.${k}`)} value={unitChoice(f[k])} onChange={(e) => set(k, e.target.value)} error={err(k)} hint={defaultUnits.length ? undefined : t("more.oneUnit")}>
                  <option value="">{t("more.baseUnit", { unit: baseName })}</option>
                  {defaultUnits.map((u) => <option key={u.key} value={u.unitId}>{unitLabel(u.unitId)}</option>)}
                </Field>
              ))}
              <Field label={t("more.minSalePrice", { currency: f.priceCurrency })} value={f.minSalePrice} onChange={(e) => set("minSalePrice", e.target.value)} inputMode="decimal" dir="ltr"
                disabled={!priceEdit} error={err("minSalePrice")} hint={priceEdit ? t("more.minSalePriceHint", { unit: baseName }) : t("more.minSalePriceLocked")} />
              <Field label={t("more.reorderQty")} value={f.reorderQty} onChange={(e) => set("reorderQty", e.target.value)} inputMode="decimal" dir="ltr" error={err("reorderQty")} hint={t("more.reorderQtyHint", { unit: baseName })} />
              {suppliers.length > 0 ? (
                <SearchSelect label={t("more.supplier")} messages={ui.select} value={f.preferredSupplierId} onChange={(v) => set("preferredSupplierId", v)} error={err("preferredSupplierId")} placeholder={t("more.noSupplier")}
                  clearable disabled={!canManage} options={suppliers.filter((s) => s.isActive || s.id === f.preferredSupplierId).map((s) => ({ value: s.id, label: s.name, hint: s.code }))} />
              ) : null}
              <Field label={t("more.brand")} value={f.brand} onChange={(e) => set("brand", e.target.value)} suggestions={brands} autoComplete="off" maxLength={100} error={err("brand")} />
              <Field label={t("more.hsCode")} value={f.hsCode} onChange={(e) => set("hsCode", e.target.value)} inputMode="numeric" dir="ltr" maxLength={40} error={err("hsCode")} hint={t("more.hsCodeHint")} />
              <Field label={t("more.weightKg")} value={f.weightKg} onChange={(e) => set("weightKg", e.target.value)} inputMode="decimal" dir="ltr" error={err("weightKg")} hint={t("more.perUnit", { unit: baseName })} />
              <Field label={t("more.volumeM3")} value={f.volumeM3} onChange={(e) => set("volumeM3", e.target.value)} inputMode="decimal" dir="ltr" error={err("volumeM3")} hint={t("more.perUnit", { unit: baseName })} />
            </div>
            <Field as="textarea" label={t("more.description")} value={f.description} onChange={(e) => set("description", e.target.value)} rows={3} maxLength={2000} error={err("description")} />
          </div>
        </Card>
      </fieldset>

      <Card>
        <fieldset disabled={!priceEdit} style={{ border: 0, padding: 0, margin: 0, minWidth: 0 }} className="mz-stack">
          <h2 className="mz-h-feature">{t("prices")}</h2>
          <Field as="select" label={t("currency")} value={f.priceCurrency} onChange={(e) => changeCurrency(e.target.value as Currency)} error={err("priceCurrency")}
            hint={f.priceCurrency === "USD" ? t("currencyUsdHint") : t("currencySdgHint")}>
            <option value="SDG">{t("currencySdg")}</option>
            <option value="USD">{t("currencyUsd")}</option>
          </Field>
          {currencyChanged ? <Banner tone="warn">{t("currencyChanged")}</Banner> : null}
          {canManage && !canPrices ? <p className="mz-meta">{t("pricesReadOnly")}</p> : null}
          {!canManage && canPrices ? <p className="mz-meta">{t("pricesNeedItems")}</p> : null}
          <div className="mz-table-wrap">
            <table className="mz-table mz-table--dense">
              <thead>
                <tr>
                  <th scope="col">{t("unit")}</th>
                  {lists.map((l) => <th scope="col" key={l.id} className="mz-num">{nameOf(l, locale)} <span className="mz-meta">({f.priceCurrency})</span></th>)}
                </tr>
              </thead>
              <tbody>
                {f.units.filter((u) => u.unitId).map((u) => (
                  <tr key={u.key}>
                    <th scope="row">{unitLabel(u.unitId)}</th>
                    {lists.map((l) => {
                      const k = priceKey(l.id, u.unitId);
                      return (
                        <td key={l.id} className="mz-num">
                          <input className="mz-field__input mz-price-input" dir="ltr" inputMode="decimal" aria-label={t("priceLabel", { list: nameOf(l, locale), unit: unitLabel(u.unitId) })}
                            aria-invalid={badCells.has(k) ? true : undefined}
                            value={f.prices[k] ?? ""}
                            onChange={(e) => { setSaved(false); setF((s) => ({ ...s, prices: { ...s.prices, [k]: e.target.value } })); }} />
                        </td>
                      );
                    })}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          {lowPrices ? <Banner tone="warn">{t("more.pricesBelowMin")}</Banner> : null}
          {Object.keys(form.fields).some((k) => k.startsWith("prices")) ? <Banner tone="error">{t("pricesInvalid")}</Banner> : null}
        </fieldset>
      </Card>

      {showSdg ? (
        <Card>
          <div className="mz-stack">
            <h2 className="mz-h-feature">{t("sdgTitle")}</h2>
            <p className="mz-body">{detail!.isActive ? t("sdgIntro") : t("sdgInactive")}</p>
            {sdg?.warnings.some((w) => w.code === "RATE_MISSING") ? <Banner tone="warn" action={<FixLink fix={{ id: "rate" }} />}>{t("rateMissing")}</Banner> : null}
            {sdg?.warnings.some((w) => w.code === "RATE_STALE") ? <Banner tone="warn">{t("rateStale")}</Banner> : null}
            {detail!.isActive ? <div className="mz-table-wrap">
              <table className="mz-table mz-table--dense">
                <thead>
                  <tr>
                    <th scope="col">{t("unit")}</th>
                    {lists.map((l) => <th scope="col" key={l.id} className="mz-num">{nameOf(l, locale)}</th>)}
                  </tr>
                </thead>
                <tbody>
                  {detail!.units.map((u) => (
                    <tr key={u.itemUnitId}>
                      <th scope="row">{unitLabel(u.unitId)}</th>
                      {lists.map((l) => {
                        const v = sdgFor(l.id, u.unitId);
                        return (
                          <td key={l.id} className="mz-num" data-testid={l.isDefault ? `sdg-price-${unitLabel(u.unitId)}` : undefined}>
                            {v && v.amount !== null ? <Amount value={fmtNum(v.amount)} currency="SDG" /> : "—"}
                            {v?.source === "branch" ? <span className="mz-tag">{t("branchPriceTag")}</span> : null}
                          </td>
                        );
                      })}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div> : null}
          </div>
        </Card>
      ) : null}

      {costVisible && costLabels && editing ? (
        <Card>
          <div className="mz-stack">
            <h2 className="mz-h-feature">{costLabels.title}</h2>
            {detail!.cost ? (
              <dl className="mz-stack">
                <div className="mz-row"><dt className="mz-field__label">{costLabels.avg.replace("{unit}", baseName)}</dt><dd><Amount value={fmtNum(detail!.cost.avg)} currency="SDG" /></dd></div>
                <div className="mz-row"><dt className="mz-field__label">{costLabels.last.replace("{unit}", baseName)}</dt><dd>{detail!.cost.last ? <Amount value={fmtNum(detail!.cost.last)} currency="SDG" /> : "—"}</dd></div>
              </dl>
            ) : <p className="mz-body">{costLabels.none}</p>}
          </div>
        </Card>
      ) : null}

      {canManage ? (
        <div className="mz-sticky-bar">
          <div className="mz-row">
            <Button variant="primary" type="submit" disabled={form.pending}>{form.pending ? c("loading") : t("save")}</Button>
            <Link className="mz-btn" href={keepBranch(`/${companyId}/inventory/items`)}>{c("cancel")}</Link>
          </div>
        </div>
      ) : (
        <Link className="mz-link mz-link--tap" href={keepBranch(`/${companyId}/inventory/items`)}>{c("back")}</Link>
      )}

    </form>
    {editing && canPrices ? (
      <BranchPrices companyId={companyId} detail={detail!} priceLists={priceLists.filter((l) => l.isActive)} branches={branches} unitLabel={unitLabel} />
    ) : null}
    </>
  );
}

/** Branch-specific prices: a price of one unit in one list for one branch wins over the list price; an empty price deletes it. */
function BranchPrices({ companyId, detail, priceLists, branches, unitLabel }: {
  companyId: string; detail: ItemDetail; priceLists: PriceListRow[]; branches: Branch[]; unitLabel: (id: string) => string;
}) {
  const t = useTranslations("inventory.item");
  const locale = useLocale();
  const ui = useUiMessages();
  const router = useRouter();
  const form = useActionForm(setBranchPriceAction);
  const [branchId, setBranchId] = useState(branches[0]?.id ?? "");
  const [listId, setListId] = useState(priceLists.find((l) => l.isDefault)?.id ?? priceLists[0]?.id ?? "");
  const [itemUnitId, setItemUnitId] = useState(detail.units[0]?.itemUnitId ?? "");
  const [price, setPrice] = useState("");
  const [done, setDone] = useState<string | null>(null);
  const branchName = new Map(branches.map((b) => [b.id, nameOf(b, locale)]));
  const listName = new Map(priceLists.map((l) => [l.id, nameOf(l, locale)]));
  const unitOfItemUnit = new Map(detail.units.map((u) => [u.itemUnitId, u.unitId]));

  async function submit(next: { branchId: string; listId: string; itemUnitId: string; price: string }, message: string) {
    setDone(null);
    const res = await form.submit({ companyId, branchId: next.branchId, priceListId: next.listId, itemUnitId: next.itemUnitId, price: next.price });
    if (res?.ok) { setDone(message); setPrice(""); router.refresh(); }
  }

  return (
    <Card>
      <div className="mz-stack" role="group" aria-label={t("branchPrices")}>
        <h2 className="mz-h-feature">{t("branchPrices")}</h2>
        <p className="mz-body">{t("branchPricesIntro", { currency: detail.priceCurrency })}</p>
        {done ? <Banner tone="info">{done}</Banner> : null}
        {form.error ? <Banner tone="error">{form.error}</Banner> : null}
        {detail.branchPrices.length ? (
          <ul className="mz-list">
            {detail.branchPrices.map((p) => (
              <li key={`${p.branchId}${p.priceListId}${p.itemUnitId}`}>
                <span>{branchName.get(p.branchId) ?? "—"} · {listName.get(p.priceListId) ?? "—"} · {unitLabel(unitOfItemUnit.get(p.itemUnitId) ?? "")}</span>
                <span><Amount value={fmtNum(p.price)} currency={detail.priceCurrency} />{" "}
                  <Button variant="ghost" disabled={form.pending} onClick={() => submit({ branchId: p.branchId, listId: p.priceListId, itemUnitId: p.itemUnitId, price: "" }, t("branchPriceDeleted"))}>
                    {t("deleteBranchPrice")}
                  </Button>
                </span>
              </li>
            ))}
          </ul>
        ) : <p className="mz-meta">{t("noBranchPrices")}</p>}
        <div className="mz-filters">
          <SearchSelect label={t("branch")} messages={ui.select} value={branchId} onChange={setBranchId} error={form.fields.branchId}
            options={branches.map((b) => ({ value: b.id, label: nameOf(b, locale) }))} />
          <SearchSelect label={t("priceList")} messages={ui.select} value={listId} onChange={setListId} error={form.fields.priceListId}
            options={priceLists.map((l) => ({ value: l.id, label: nameOf(l, locale) }))} />
          <Field as="select" label={t("unit")} value={itemUnitId} onChange={(e) => setItemUnitId(e.target.value)} error={form.fields.itemUnitId}>
            {detail.units.map((u) => <option key={u.itemUnitId} value={u.itemUnitId}>{unitLabel(u.unitId)}</option>)}
          </Field>
          <Field label={t("branchPrice")} value={price} onChange={(e) => setPrice(e.target.value)} inputMode="decimal" dir="ltr" error={form.fields.price} hint={t("branchPriceHint")} />
        </div>
        <div>
          <Button onClick={() => submit({ branchId, listId, itemUnitId, price }, price.trim() === "" ? t("branchPriceDeleted") : t("branchPriceSaved"))} disabled={form.pending || !branchId || !listId || !itemUnitId}>
            {t("saveBranchPrice")}
          </Button>
        </div>
      </div>
    </Card>
  );
}

/** ItemForm that opens empty on the next visit after a successful create (FreshForm, T007 T7-F). Editing an item, or a refused save, keeps the form as it is. */
export function ItemForm(props: Parameters<typeof ItemFormBody>[0]) {
  return <FreshForm><ItemFormBody {...props} /></FreshForm>;
}
