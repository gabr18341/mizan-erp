// Cancellations and reversals made after a line was counted (T014): they correct the record and are not taken for goods that moved, so they do not stand under
// «moved after the count». Said before the post, item by item: when the goods really came back (or left), the item has to be counted again.
import { getTranslations } from "next-intl/server";
import { Alert } from "@/components/ui/Alert";
import type { CountDetail, CountReview, DocNames } from "@/types/stock";
import { fmtNum, isolated, itemLabel, unitLabel } from "./stock-format";

const NAMED = 10;

export async function CountCorrections({ review, lines, names, locale }: { review: CountReview | null | undefined; lines: CountDetail["lines"]; names: DocNames; locale: string }) {
  const found = (review?.lines ?? []).filter((e) => e.correctedMoves > 0);
  if (found.length === 0) return null;
  const t = await getTranslations("inventory.stock.counts");
  const by = new Map(lines.map((l) => [l.id, l]));
  const items = found.slice(0, NAMED).flatMap((e) => {
    const l = by.get(e.lineId);
    if (!l) return [];
    const batch = l.batchId ? ` (${isolated(names.batches[l.batchId]?.batchNo ?? "—")})` : "";
    return [`${itemLabel(names, l.itemId, locale)}${batch}: ${isolated(`${e.correctedQty.startsWith("-") || e.correctedQty === "0" ? "" : "+"}${fmtNum(e.correctedQty)}`)} ${unitLabel(names, names.items[l.itemId]?.baseUnitId, locale)}`];
  }).join(locale === "en" ? ", " : "، ");
  return (
    <Alert tone="warning">
      {t("corrected.title", { count: found.reduce((n, e) => n + e.correctedMoves, 0) })} {items}{found.length > NAMED ? ` ${t("late.more", { count: found.length - NAMED })}` : "."} {t("corrected.body")}
    </Alert>
  );
}
