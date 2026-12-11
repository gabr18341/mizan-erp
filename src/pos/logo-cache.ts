// The company logo on the device (T004 follow-ups Task 6): the till prints receipts offline, so the logo is downloaded while online (after the
// bootstrap and each delta) and kept in the device database as a data URL (meta "logo" = {path, dataUrl}). Review Focus 2:
//  * the path unchanged = nothing to do (no download on every delta);
//  * the path null = the logo was removed in the settings: it is deleted here too;
//  * a failed or refused download keeps the logo there was (the receipt prints the last good logo, or none), and never throws;
//  * the bytes decide the type (PNG / JPEG / WebP signatures), not the server's Content-Type, and the stored value is checked again when read
//    (cachedLogo), so nothing but a data:image/(png|jpeg|webp) base64 URL ever reaches the print frame.
import { getMeta, setMeta } from "./local-repository";
import type { PosDb } from "./local-repository";
import { safeLogo } from "./print/receipt-core";

const KEY = "logo";

/** The bucket's file_size_limit (company-logos, migration 20270113000020): a larger download is not a logo the settings could have stored. */
export const LOGO_CACHE_MAX_BYTES = 204_800;

export type CachedLogo = { path: string; dataUrl: string };

function sniff(b: Uint8Array): "image/png" | "image/jpeg" | "image/webp" | null {
  if (b.length >= 8 && b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4e && b[3] === 0x47 && b[4] === 0x0d && b[5] === 0x0a && b[6] === 0x1a && b[7] === 0x0a) return "image/png";
  if (b.length >= 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) return "image/jpeg";
  if (b.length >= 12 && b[0] === 0x52 && b[1] === 0x49 && b[2] === 0x46 && b[3] === 0x46 && b[8] === 0x57 && b[9] === 0x45 && b[10] === 0x42 && b[11] === 0x50) return "image/webp";
  return null;
}

function base64(b: Uint8Array): string {
  let s = "";
  for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return btoa(s);
}

function stored(v: unknown): CachedLogo | null {
  if (!v || typeof v !== "object") return null;
  const { path, dataUrl } = v as { path?: unknown; dataUrl?: unknown };
  return typeof path === "string" && safeLogo(dataUrl) ? { path, dataUrl: dataUrl as string } : null;
}

/**
 * Brings the device's logo in line with the server's companies.logo_path (pos_bootstrap / pos_delta company.logo_path). `fetchBlob` downloads
 * the object (company-logos, with the member's session). Never throws.
 */
export async function syncLogo(db: PosDb, logoPath: string | null, fetchBlob: (path: string) => Promise<Blob>): Promise<void> {
  try {
    const current = stored(await getMeta<unknown>(db, KEY));
    if (logoPath === null) {
      await db.meta.delete(KEY);
      return;
    }
    if (current?.path === logoPath) return;
    const blob = await fetchBlob(logoPath);
    if (blob.size <= 0 || blob.size > LOGO_CACHE_MAX_BYTES) return;
    const bytes = new Uint8Array(await blob.arrayBuffer());
    const type = sniff(bytes);
    if (!type) return;
    const dataUrl = `data:${type};base64,${base64(bytes)}`;
    if (!safeLogo(dataUrl)) return;
    await setMeta(db, KEY, { path: logoPath, dataUrl } satisfies CachedLogo);
  } catch {
    // offline, the object is gone, or storage refused it: the logo there was stays (the next contact tries again)
  }
}

/** The logo to print (a checked data URL), or null: none, or a stored value that is not a PNG / JPEG / WebP base64 data URL. */
export async function cachedLogo(db: PosDb): Promise<string | null> {
  try {
    return stored(await getMeta<unknown>(db, KEY))?.dataUrl ?? null;
  } catch {
    return null;
  }
}
