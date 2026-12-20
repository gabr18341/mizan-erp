import { getLocale, getTranslations } from "next-intl/server";
import { Card } from "@/components/ui/Card";
import { DataTable } from "@/components/ui/DataTable";
import { Stack } from "@/components/ui/layout";
import { Link } from "@/components/ui/Link";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { EmptyState } from "@/components/ui/states";
import { Heading, Text } from "@/components/ui/text";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import { sumDecimal } from "@/lib/money/decimal-sum";
import type { ItemWarehouseBalance } from "@/types/inventory";
import { fmtNum, nameOf } from "./format";

/**
 * T007 Task 6: the item page's stock on hand, one row per warehouse the member can see (stock_balances under RLS), with the total.
 * A server component: no client code is added to the route. Quantities only: the rows carry no cost, so none can be shown. An inactive
 * warehouse that still holds stock is listed and marked. A member who does not cover every branch is told that the total is HIS
 * warehouses', so a branch manager does not read it as the company's stock. The item card link opens the report with the code filled in.
 */
export async function ItemStockCard({ companyId, itemCode, unitName, rows, mine, branchId }: {
  companyId: string;
  itemCode: string;
  /** the base unit's name: every figure is in it */
  unitName: string;
  rows: ItemWarehouseBalance[];
  /** the member does not cover every branch */
  mine: boolean;
  /** the shell's current branch, carried by the item card link */
  branchId: string | null;
}) {
  const [t, locale] = await Promise.all([getTranslations("inventory.item.stock"), getLocale()]);
  const qty = (v: string) => <Text variant="num" as="span">{fmtNum(v)}</Text>;
  const total = sumDecimal(rows.map((r) => r.qty)) ?? "0";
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
              ]}
              footer={{ warehouse: t("total"), qty: <span data-testid="item-stock-total">{qty(total)} {unitName}</span> }}
            />
          )}
          {mine ? <Text variant="meta" testId="item-stock-scope">{t("mine")}</Text> : null}
          <Text variant="meta">{t("transitNote")}</Text>
          <Link href={cardHref} tap>{t("itemCard")}</Link>
        </Stack>
      </section>
    </Card>
  );
}
