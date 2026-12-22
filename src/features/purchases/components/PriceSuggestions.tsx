"use client";

import { useTranslations } from "next-intl";
import { useState } from "react";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { CellInput } from "@/components/ui/inputs";
import { Stack } from "@/components/ui/layout";
import { Heading, Text } from "@/components/ui/text";
import { isStaleActionError } from "@/lib/actions/stale-action";
import type { PriceSuggestion } from "@/types/purchases";
import { setSalePriceAction } from "../actions";
import { priceInPounds, typed } from "../purchase-model";
import { purchaseMessage } from "./purchase-errors";
import { money } from "./format";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";

/**
 * After a purchase (PRD 05 §4): per item and unit whose cost moved, the cost before and now, the current sale price and its margin, and a
 * quick edit of the price on the default list. Shown only to a holder of inventory.prices.manage (the page hides it otherwise); the edit
 * itself also needs inventory.items.manage (item_upsert), else the item's page is offered.
 */
export function PriceSuggestions({ companyId, suggestions, names, canEdit, usdRate }: {
  companyId: string; suggestions: PriceSuggestion[]; names: Map<string, string>; canEdit: boolean;
  /** today's USD rate: a USD-priced item's new price is also shown in pounds (I-3) */
  usdRate: string | null;
}) {
  const keepBranch = useKeepBranch();
  const t = useTranslations("purchases.prices");
  const tp = useTranslations("purchases.errors");
  const te = useTranslations("errors");
  const [values, setValues] = useState<Record<string, string>>({});
  const [state, setState] = useState<Record<string, { pending?: boolean; done?: boolean; error?: string }>>({});
  const key = (s: PriceSuggestion) => `${s.item_id}:${s.unit_id}`;

  async function save(s: PriceSuggestion) {
    const k = key(s);
    // the price as typed, normalised once (I-2): Arabic digits and separators are a price too
    const price = typed(values[k]);
    if (!/^\d+(\.\d{1,4})?$/.test(price)) return setState((x) => ({ ...x, [k]: { error: t("invalid") } }));
    setState((x) => ({ ...x, [k]: { pending: true } }));
    let stale = false;
    const res = await setSalePriceAction({ companyId, itemId: s.item_id, unitId: s.unit_id, price }).catch((e: unknown) => { stale = isStaleActionError(e); return undefined; });
    setState((x) => ({ ...x, [k]: res?.ok ? { done: true } : { error: res ? purchaseMessage(tp, te, res) ?? te("UNKNOWN") : te(stale ? "staleVersion" : "network") } }));
  }

  return (
    <Card>
      <Stack>
        <Heading>{t("title")}</Heading>
        <Text variant="meta">{t("intro")}</Text>
        <DataTable label={t("title")} rows={suggestions} rowKey={key} editable={canEdit} gridFrom="md"
          rowAttrs={(s) => ({ "data-testid": `suggest-${s.item_id}` })}
          columns={[
            { key: "item", header: t("item"), kind: "name", cell: (s) => <bdi>{names.get(key(s)) ?? ""}</bdi> },
            { key: "before", header: t("before"), kind: "num", cell: (s) => <bdi dir="ltr">{money(s.old_cost)}</bdi> },
            { key: "now", header: t("now"), kind: "num", cell: (s) => <bdi dir="ltr">{money(s.new_cost)}</bdi> },
            { key: "price", header: t("price"), kind: "num", cell: (s) => (s.current_price === null ? t("noPrice") : <bdi dir="ltr">{money(s.current_price, s.price_currency)}</bdi>) },
            { key: "margin", header: t("margin"), kind: "num", cell: (s) => (s.margin_pct === null ? "—" : <bdi dir="ltr">{`${s.margin_pct}%`}</bdi>) },
            { key: "edit", header: t("newPrice"), kind: "num", size: "l", hidden: !canEdit, cell: (s) => {
              // the price is stored in the item's own currency (I-3); a USD price is also shown in pounds at today's rate
              const pounds = s.price_currency === "USD" && (values[key(s)] ?? "").trim() ? priceInPounds(values[key(s)] ?? "", "USD", usdRate) : null;
              return (
              <Stack>
                <CellInput label={t("newPriceOf", { item: names.get(key(s)) ?? "", currency: s.price_currency })} value={values[key(s)] ?? ""} inputMode="decimal" dir="ltr"
                  placeholder={s.price_currency} onChange={(e) => setValues((v) => ({ ...v, [key(s)]: e.target.value }))} />
                <Text variant="meta">{s.price_currency === "USD"
                  ? (pounds ? t("inPounds", { amount: money(pounds, "SDG") }) : usdRate ? t("inCurrency", { currency: s.price_currency }) : t("noRate"))
                  : t("inCurrency", { currency: s.price_currency })}</Text>
                <Button type="button" variant="ghost" pending={state[key(s)]?.pending} onClick={() => void save(s)}>{t("save")}</Button>
                {state[key(s)]?.done ? <Text variant="meta">{t("saved")}</Text> : null}
                {state[key(s)]?.error ? <Text variant="meta">{state[key(s)]?.error}</Text> : null}
              </Stack>
              );
            } },
            { key: "open", header: t("open"), kind: "actions", hidden: canEdit, cell: (s) => <Button variant="ghost" href={keepBranch(`/${companyId}/inventory/items/${s.item_id}`)}>{t("open")}</Button> },
          ]} />
        {!canEdit ? <Alert tone="info">{t("editWho")}</Alert> : null}
      </Stack>
    </Card>
  );
}
