// Bankak receipt image: what the storage bucket accepts (decision I of migration 20270112000007). Kept apart from schemas.ts so
// the sale form can read it without loading zod in the browser (the page's 200 KB first-load budget).
export const ATTACHMENT_TYPES = ["image/jpeg", "image/png", "image/webp", "application/pdf"] as const;
// 4 MB: Vercel refuses a function request body above 4.5 MB, and the multipart envelope adds a little. The bucket itself accepts 5 MB.
export const ATTACHMENT_MAX_BYTES = 4 * 1024 * 1024;
/** The Server Action body limit (next.config.ts): the file plus the multipart envelope, still under Vercel's 4.5 MB. */
export const ATTACHMENT_BODY_LIMIT_BYTES = ATTACHMENT_MAX_BYTES + 64 * 1024;

/** "type" / "size" = the reason a file is refused before it is sent (and again by the action); null = fine. */
export function attachmentProblem(file: { size: number; type: string }): "type" | "size" | null {
  if (!(ATTACHMENT_TYPES as readonly string[]).includes(file.type)) return "type";
  if (file.size <= 0 || file.size > ATTACHMENT_MAX_BYTES) return "size";
  return null;
}
