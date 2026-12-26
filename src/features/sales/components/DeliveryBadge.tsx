import { getTranslations } from "next-intl/server";
import { StatusBadge } from "@/components/ui/StatusBadge";
import { deliveredOf } from "@/lib/inventory/deliveries";
import { qty } from "./format";
import type { DeliveryState } from "@/types/sales";

/** «لم تُسلَّم», «سُلِّمت جزئياً (12 من 20)», «سُلِّمت»: how far an invoice delivered later has come (T012). */
export async function DeliveryBadge({ state }: { state: DeliveryState }) {
  const t = await getTranslations("inventory.deliveries.state");
  const of = deliveredOf(state);
  // everything of it was cancelled before it left: nothing was delivered, and nothing is waiting
  const over = state.status === "done" && Number(of.delivered) === 0;
  return <StatusBadge tone={state.status === "done" ? (over ? "cancelled" : "posted") : "draft"}>{t(over ? "over" : state.status, { delivered: qty(of.delivered), sold: qty(of.sold) })}</StatusBadge>;
}
