import { getTranslations } from "next-intl/server";
import { StatusBadge } from "@/components/ui/StatusBadge";
import type { ReceiptState } from "@/types/purchases";
import { receiptWord } from "../purchase-model";
import { qty } from "./format";

/** «لم تُستلم», «استُلمت جزئيًا (40 من 100)», «استُلمت»: how far a purchase received later has come (T013). */
export async function ReceiptBadge({ state }: { state: ReceiptState }) {
  const t = await getTranslations("purchases.receipt.state");
  const word = receiptWord(state);
  return <StatusBadge tone={state.status !== "done" ? "draft" : word === "closed" ? "cancelled" : "posted"}>{t(word, { received: qty(state.received), ordered: qty(state.ordered) })}</StatusBadge>;
}
