// Shared pieces of the voucher views (nav round N4a round 1: each page imports only its own view, so a page ships only its own client parts).
import { getTranslations } from "next-intl/server";
import type { VoucherDirection, VoucherStatus } from "@/types/voucher";
import type { VoucherCostLabels } from "./voucher-model";

export type VoucherTab = "drafts" | "posted" | "all";
export const TONE: Record<VoucherStatus, "draft" | "posted" | "cancelled"> = { draft: "draft", posted: "posted", cancelled: "cancelled" };
/** the statuses a list tab asks for */
export const TAB_STATUS: Record<VoucherTab, VoucherStatus[] | undefined> = { drafts: ["draft"], posted: ["posted"], all: undefined };

/** The cost words, read for a cost holder only (server-only messages): everyone else gets none, so none can reach their page. */
export async function costWords(costVisible: boolean): Promise<VoucherCostLabels | undefined> {
  if (!costVisible) return undefined;
  const tk = await getTranslations("inventoryCost.vouchers");
  return { unitCost: tk("unitCost"), average: tk("costAverage"), unknown: tk("costUnknown") };
}

/** The page's intro; a receipt's adds the sentence about the cost for a cost holder only (the other members' page never mentions cost). */
export async function introOf(direction: VoucherDirection, costVisible: boolean): Promise<string> {
  const t = await getTranslations("inventory.stock.vouchers");
  if (!costVisible || direction !== "receipt") return t(`${direction}.intro`);
  const tk = await getTranslations("inventoryCost.vouchers");
  return `${t("receipt.intro")} ${tk("receiptIntro")}`;
}

