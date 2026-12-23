// A downloaded company logo as the data URL the till's print templates take (print/receipt-core.ts logoImg). Apart from the device's cache
// (logo-cache.ts), so the shifts page prints a Z with the logo without carrying the device database.
import { safeLogo } from "./print/receipt-core";

/** The bucket's file_size_limit (company-logos, migration 20270113000020): a larger download is not a logo the settings could have stored. */
export const LOGO_CACHE_MAX_BYTES = 204_800;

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

/** The bytes decide the type, not the server's Content-Type; null = not a PNG / JPEG / WebP the settings could have stored. */
export async function logoDataUrl(blob: Blob): Promise<string | null> {
  if (blob.size <= 0 || blob.size > LOGO_CACHE_MAX_BYTES) return null;
  const bytes = new Uint8Array(await blob.arrayBuffer());
  const type = sniff(bytes);
  return type ? safeLogo(`data:${type};base64,${base64(bytes)}`) : null;
}
