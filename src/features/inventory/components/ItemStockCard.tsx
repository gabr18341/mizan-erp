import { getLocale, getTranslations } from "next-intl/server";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { EmptyState } from "@/components/ui/states";
import { Heading, Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { availableOf } from "@/lib/inventory/available";
import { sumDecimal } from "@/lib/money/decimal-sum";
import type { ItemWarehouseBalance } from "@/types/inventory";
import { fmtNum, nameOf } from "./format";

/**
 * T007 Task 6: the item page's stock on hand, one row per warehouse the member can see (stock_balances under RLS), with the total.
 * A server component: no client code is added to the route. Quantities only: the rows carry no cost, so none can be shown. An inactive
 * warehouse that still holds stock is listed and marked. The scope is the shell's branch (one rule with the inventory reports) and is
 * labelled, so a branch manager does not read his figure as the company's. The item card link opens the report with the code filled in
 * and the same branch, so the card and the report agree.
 */
export async function ItemStockCard({ companyId, itemCode, unitName, rows, scopeLabel, branchId }: {
  companyId: string;
  itemCode: string;
  /** the base unit's name: every figure is in it */
  unitName: string;
  rows: ItemWarehouseBalance[];
  /** what the figures cover, as the inventory reports label it (stockScope): a branch, «كل فروعك», or the whole company */
  scopeLabel: string;
  /** the shell's current branch: the scope of the rows, and carried by the item card link so the report covers the same warehouses */
  branchId: string | null;
}) {
  const [t, locale] = await Promise.all([getTranslations("inventory.item.stock"), getLocale()]);
  const qty = (v: string) => <Text variant="num" as="span">{fmtNum(v)}</Text>;
  const total = sumDecimal(rows.map((r) => r.qty)) ?? "0";
  const reserved = sumDecimal(rows.map((r) => r.reserved)) ?? "0";
  const cardHref = hrefWithBranch(`/${companyId}/inventory/reports/item-card?item=${encodeURIComponent(itemCode)}`, branchId);
  return (
    <Card>
      <section aria-labelledby="item-stock-title" data-testid="item-stock">
        <Stack>
          <Heading id="item-stock-title">{t("title")}</Heading>
          {rows.length === 0 ? (
            <EmptyState>{t("empty")}</EmptyState>
          ) : (
            <DataTable
              label={t("label")}
              rows={rows}
              rowKey={(r) => r.warehouseId}
              rowState={(r) => (r.isActive ? undefined : "inactive")}
              rowAttrs={() => ({ "data-testid": "item-stock-row" })}
              columns={[
                {
                  key: "warehouse", header: t("warehouse"), kind: "name",
                  cell: (r) => <>{nameOf(r, locale)}{r.isActive ? null : <> <StatusBadge tone="cancelled">{t("inactive")}</StatusBadge></>}</>,
                },
                { key: "qty", header: t("qty"), kind: "num", cell: (r) => <>{qty(r.qty)} {unitName}</>, cellTestId: () => "item-stock-qty" },
                { key: "reserved", header: t("reserved"), kind: "num", cell: (r) => qty(r.reserved), cellTestId: () => "item-stock-reserved" },
                { key: "available", header: t("available"), kind: "num", cell: (r) => qty(availableOf(r.qty, r.reserved)), cellTestId: () => "item-stock-available" },
              ]}
              footer={{ warehouse: t("total"), qty: <span data-testid="item-stock-total">{qty(total)} {unitName}</span>, reserved: qty(reserved), available: qty(availableOf(total, reserved)) }}
            />
          )}
          <Text variant="meta" testId="item-stock-scope">{t("scope", { scope: scopeLabel })}</Text>
          <Text variant="meta">{t("transitNote")}</Text>
          {reserved !== "0" ? <Text variant="meta">{t("reservedNote")}</Text> : null}
          <Link href={cardHref} tap>{t("itemCard")}</Link>
        </Stack>
      </section>
    </Card>
  );
}
