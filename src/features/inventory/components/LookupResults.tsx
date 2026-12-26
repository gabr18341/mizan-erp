"use client";

import { useLocale, useTranslations } from "next-intl";
import Link from "next/link";
import { Amount } from "@/components/ui/Amount";
import { FixLink } from "@/components/ui/FixLink";
import { Banner } from "@/components/ui/Banner";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { hrefWithBranch } from "@/lib/branch/current-branch";
import type { LookupResult } from "@/types/inventory";
import { PageState } from "@/components/ui/Alert";
import { fmtNum, itemHref, nameOf } from "./format";
import { optionPicture } from "./ItemThumb";

/**
 * The answer of /api/inventory/lookup (item_lookup, plus the scale-label reading): matched items with the pound price the SERVER
 * computed for each unit. Reused by every screen that searches items. An item link carries the shell's current branch (currentBranch),
 * like the items list's row links, so opening an item from the search keeps the scope.
 */
export function LookupResults({ companyId, result, onPick, currentBranch = null }: {
  companyId: string; result: LookupResult; onPick?: (id: string) => void; currentBranch?: string | null;
}) {
  const t = useTranslations("inventory.lookup");
  const locale = useLocale();
  const kinds = { barcode: t("matchBarcode"), code: t("matchCode"), name: t("matchName") } as const;
  const warn = (c: string) => result.warnings.some((w) => w.code === c);
  return (
    <div className="mz-stack" data-testid="lookup-results">
      {result.scaleRejected ? <PageState tone="error">{t("scaleRejected")}</PageState> : null}
      {result.scale ? (
        <Banner tone="info">{t(result.scale.kind === "weight" ? "scaleWeight" : "scalePrice", { value: fmtNum(result.scale.value) })}</Banner>
      ) : null}
      {warn("RATE_MISSING") ? <Banner tone="warn" action={<FixLink fix={{ id: "rate" }} />}>{t("rateMissing")}</Banner> : null}
      {warn("RATE_STALE") ? <Banner tone="warn">{t("rateStale")}</Banner> : null}
      {result.items.length === 0 && !result.scaleRejected ? (
        <div className="mz-stack">
          <p className="mz-body">{t("none")}</p>
          <p className="mz-meta">{t("noneHint")}</p>
        </div>
      ) : null}
      {result.items.length > 0 ? (
        <ul className="mz-results">
          {result.items.map((it) => {
            const shown = it.units.filter((u) => u.itemUnitId === it.matchedItemUnitId).concat(it.units.filter((u) => u.itemUnitId !== it.matchedItemUnitId));
            return (
              <li key={it.id}>
                <div className="mz-row">
                  {optionPicture(companyId, result.items, it.thumbPath)}
                  <Link className="mz-link" href={hrefWithBranch(itemHref(companyId, it.id), currentBranch)} onClick={() => onPick?.(it.id)}>
                    {nameOf(it, locale)}
                  </Link>
                  <span className="mz-code">{it.code}</span>
                  <StatusBadge tone="neutral">{kinds[it.match]}</StatusBadge>
                  {it.brand ? <span className="mz-meta">{it.brand}</span> : null}
                </div>
                <ul className="mz-chips">
                  {shown.map((u) => (
                    <li key={u.itemUnitId} className="mz-meta">
                      <span>
                        {u.nameAr}
                        {u.factor !== "1" && u.factor !== "1.000000" ? <> ({fmtNum(u.factor)})</> : null}
                      </span>
                      {u.price && u.price.amount !== null ? <Amount value={fmtNum(u.price.amount)} currency="SDG" /> : <span>{t("noPrice")}</span>}
                      {u.price?.source === "branch" ? <span className="mz-tag">{t("branchPrice")}</span> : null}
                    </li>
                  ))}
                </ul>
              </li>
            );
          })}
        </ul>
      ) : null}
    </div>
  );
}
