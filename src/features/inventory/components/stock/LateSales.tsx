// A posted count that till sales made BEFORE the counting reached afterwards (T014): its stock now shows less than what is there. Said to the owner and to who
// posted the count, on the counts list (where the bell leads) and on the count itself, with the way to put it right.
import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import { Button } from "@/components/ui/Button";
import { Link } from "@/components/ui/Link";
import { correctCountPath } from "@/lib/inventory/counts";
import type { DocNames, LateCount } from "@/types/stock";
import { fmtNum, isolated, itemLabel, unitLabel, warehouseLabel } from "./stock-format";
import { base } from "./views-common";
import type { StockCtx } from "./views-common";

const NAMED = 5;

export async function LateSales({ ctx, late, names, locale }: { ctx: StockCtx; late: LateCount[]; names: DocNames; locale: string }) {
  if (late.length === 0) return null;
  const t = await getTranslations("inventory.stock.counts");
  return late.map((c) => {
    const items = c.items.slice(0, NAMED).map((i) => `${itemLabel(names, i.itemId, locale)}: ${fmtNum(i.qty)} ${unitLabel(names, names.items[i.itemId]?.baseUnitId, locale)}`).join(locale === "en" ? ", " : "، ");
    return (
      <Alert key={c.countId} tone="warning" action={ctx.can.count ? <Button variant="ghost" href={base(ctx, correctCountPath(c).replace("inventory/", ""))}>{t("late.correct")}</Button> : undefined}>
        <Link href={base(ctx, `counts/${c.countId}`)}>{t("late.title", { number: isolated(c.number), warehouse: warehouseLabel(names, c.warehouseId, locale) })}</Link>{" "}
        {t("late.body", { sales: c.sales, items })}{c.items.length > NAMED ? ` ${t("late.more", { count: c.items.length - NAMED })}` : ""} {t("late.effect")}
      </Alert>
    );
  });
}
