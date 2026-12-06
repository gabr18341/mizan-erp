// Bankak receipt image: what the storage bucket accepts (decision I of migration 20270112000007). Kept apart from schemas.ts so
// the sale form can read it without loading zod in the browser (the page's 200 KB first-load budget).
export const ATTACHMENT_TYPES = ["image/jpeg", "image/png", "image/webp", "application/pdf"] as const;
export const ATTACHMENT_MAX_BYTES = 5 * 1024 * 1024;
