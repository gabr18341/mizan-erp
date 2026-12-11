// The company logo (T004 follow-ups Task 6, migration 20270113000020): what the bucket company-logos accepts. Kept apart from schemas.ts so the
// settings page and the till read it without loading zod in the browser (the routes' 200 KB first-load budget).

/** 200 KB: the bucket's file_size_limit is 204800 bytes; the check here is a little stricter so a file the page passes is never refused by storage. */
export const LOGO_MAX_BYTES = 200_000;
/** PNG, JPEG and WebP only. No SVG: the receipt prints in an iframe that must never run a script. */
export const LOGO_TYPES = ["image/png", "image/jpeg", "image/webp"] as const;
export type LogoType = (typeof LOGO_TYPES)[number];

/** The bucket (private; the till downloads with the member's session). */
export const LOGO_BUCKET = "company-logos";

/** "type" / "size" = why a file is refused before it is sent (and again by the action); null = fine. */
export function logoProblem(f: { type: string; size: number }): "type" | "size" | null {
  if (!(LOGO_TYPES as readonly string[]).includes(f.type)) return "type";
  if (f.size <= 0 || f.size > LOGO_MAX_BYTES) return "size";
  return null;
}

/** The object's extension (the insert policy and company_update_settings accept png | jpg | webp). */
export function logoExtension(type: LogoType): "png" | "jpg" | "webp" {
  return type === "image/png" ? "png" : type === "image/webp" ? "webp" : "jpg";
}

/** A logo path as company_update_settings accepts it: <company>/logo/<uuid>.(png|jpg|webp). */
export function isLogoPath(companyId: string, path: unknown): path is string {
  if (typeof path !== "string" || !/^[0-9a-f-]{36}$/.test(companyId)) return false;
  return new RegExp(`^${companyId}/logo/[0-9a-f-]{36}\\.(png|jpg|webp)$`).test(path);
}

/**
 * Why a storage upload failed, as an action error: the policy's refusal (401/403) is INSUFFICIENT_PERMISSION; the bucket's size or type limit
 * (413 / 415, or its "mime type" message) is VALIDATION_FAILED on the file (the page says which); anything else UNKNOWN.
 */
export function logoUploadFailure(error: { message?: string; status?: number | string; statusCode?: number | string }):
  { code: "INSUFFICIENT_PERMISSION" | "VALIDATION_FAILED" | "UNKNOWN"; detail?: { errors: { field: string; code: string }[] } } {
  const status = String(error.statusCode ?? error.status ?? "");
  const message = error.message ?? "";
  if (status === "401" || status === "403" || /row-level security|unauthori[sz]ed|permission/i.test(message)) return { code: "INSUFFICIENT_PERMISSION" };
  if (status === "413" || /too large|exceeded the maximum/i.test(message)) return { code: "VALIDATION_FAILED", detail: { errors: [{ field: "file", code: "size" }] } };
  if (status === "415" || /mime type/i.test(message)) return { code: "VALIDATION_FAILED", detail: { errors: [{ field: "file", code: "type" }] } };
  return { code: "UNKNOWN" };
}
