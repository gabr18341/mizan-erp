import { receiptHtml } from "./receipt-core";
import type { ReceiptData } from "./receipt-core";

/** The 58 mm thermal receipt (smaller printers: narrower column, smaller type and QR). */
export const receipt58 = (d: ReceiptData) => receiptHtml(d, 58);
