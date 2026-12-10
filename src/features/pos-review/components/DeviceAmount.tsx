import { Tag } from "@/components/ui/Tag";
import { money, qty } from "@/features/sales/components/format";
import type { Currency } from "@/types/sales";
import { deviceNumber } from "./review-messages";

/**
 * An amount (or a quantity) exactly as the till sent it: a clean number is formatted; anything else is shown as its raw text with a
 * flag (`invalidLabel`), never as 0 and never rounded (round 1, I-2). Absent = «—».
 */
export function DeviceAmount({ value, currency = "SDG", quantity, invalidLabel }: { value: unknown; currency?: Currency; quantity?: boolean; invalidLabel: string }) {
  const n = deviceNumber(value, quantity ? 6 : 2);
  if (n.kind === "none") return <>—</>;
  if (n.kind === "raw") return <><bdi dir="ltr">{n.raw}</bdi> <Tag>{invalidLabel}</Tag></>;
  return <bdi dir="ltr">{quantity ? qty(n.value) : money(n.value, currency)}</bdi>;
}
