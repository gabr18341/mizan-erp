import { sumDecimal } from "@/lib/money/decimal-sum";

/** T012: what may be sold: the balance less what is sold and not delivered. Decimal texts; may be below zero. */
export const availableOf = (onHand: string, reserved: string | undefined): string => (!reserved || reserved === "0" ? onHand : sumDecimal([onHand, `-${reserved}`]) ?? onHand);
