import { receiptHtml } from "./receipt-core";
import type { ReceiptData } from "./receipt-core";

/** The 80 mm thermal receipt (the default). */
export const receipt80 = (d: ReceiptData) => receiptHtml(d, 80);
