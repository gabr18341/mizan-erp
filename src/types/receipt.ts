import type { NamedAr } from "./delivery";

/** A numbered receipt paper (T013): the goods of one purchase invoice that came into one warehouse. Quantities only: no price has a place on it. `immediate`: they came in with the invoice. */
export type ReceiptNote = {
  id: string; number: string; kind: "immediate" | "later"; status: "posted" | "reversed"; invoiceId: string; branchId: string; warehouseId: string; warehouse: NamedAr;
  noteDate: string; deliveredBy: string | null; notes: string | null; reverseDate: string | null; reverseReason: string | null;
};
