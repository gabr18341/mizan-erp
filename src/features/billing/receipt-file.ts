// The transfer receipt image of a subscription request: what the subscription-receipts bucket accepts (migration 20270120000011 decision F).
// Kept apart from schemas.ts so the page reads it without zod. The same limits as the sales Bankak receipt (src/features/sales/attachment.ts).
export { ATTACHMENT_MAX_BYTES as RECEIPT_MAX_BYTES, ATTACHMENT_TYPES as RECEIPT_TYPES, attachmentProblem as receiptProblem } from "@/features/sales/attachment";

export const RECEIPT_BUCKET = "subscription-receipts";

const UUID = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";
const PATH = new RegExp(`^(${UUID})/${UUID}\\.(jpg|png|webp|pdf)$`);

/** '<company>/<uuid>.<ext>' (what the upload writes); the storage policy still decides who may open it. */
export function isReceiptPath(path: string): boolean {
  return PATH.test(path);
}

export function receiptExtension(type: string): "jpg" | "png" | "webp" | "pdf" {
  return type === "application/pdf" ? "pdf" : type === "image/png" ? "png" : type === "image/webp" ? "webp" : "jpg";
}
