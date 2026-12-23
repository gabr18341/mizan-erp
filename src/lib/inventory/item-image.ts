// The item's image (T009, migration 20270123000011): what the bucket item-images accepts and how its objects are named. Browser-safe, without zod (the items
// list, the pickers and the till read it).
export const ITEM_IMAGE_BUCKET = "item-images";
/** The bucket's file_size_limit is 307200 bytes; a little stricter here, so a file that passes is never refused by storage. */
export const ITEM_IMAGE_MAX_BYTES = 300_000;
/** The longest side of the image and of its thumbnail, in pixels, and what the image is squeezed towards. */
export const ITEM_IMAGE_SIDE = 800;
export const ITEM_THUMB_SIDE = 96;
export const ITEM_IMAGE_AIM_BYTES = 100_000;
/** A thumbnail is a few KB; anything above this is not one this app made (the till keeps none of them). */
export const ITEM_THUMB_MAX_BYTES = 20_000;
/** The most images one request asks links for, and the most thumbnails one request of the till brings. */
export const ITEM_LINKS_MAX = 100;
export const ITEM_THUMBS_PER_REQUEST = 20;

/** One small picture as the till's route answers: its bytes, or that it could not be read this time (it is asked for again); one that is not there is left out. */
export type ThumbAnswer = { path: string; base64: string } | { path: string; failed: true };

/** A storage refusal that says the object is not there, or not this member's: asking again gives the same answer. Anything else (no answer, 5xx, too many) may pass. */
export function isAbsent(error: { status?: number; statusCode?: string } | null | undefined): boolean {
  // storage answers 400 for many refusals and says which in the body ("404")
  const said = Number(error?.statusCode);
  const code = said >= 400 ? said : error?.status;
  return code === 400 || code === 403 || code === 404;
}

export type ItemImageType = "image/webp" | "image/jpeg" | "image/png";
const EXT: Record<ItemImageType, string> = { "image/webp": "webp", "image/jpeg": "jpg", "image/png": "png" };
export const itemImageExtension = (type: ItemImageType): string => EXT[type];

const UUID = "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}";
const PATH = new RegExp(`^(${UUID})/items/${UUID}/${UUID}\\.(webp|jpg|png)$`);
/** <company>/items/<item>/<uuid>.<ext> of this company: what the policies and item_upsert accept. */
export const isItemImagePath = (companyId: string, path: unknown): path is string => typeof path === "string" && PATH.exec(path)?.[1] === companyId;

/** The kind of picture by its first bytes, whatever the file says it is; null = none of the three. */
export function sniffImage(b: Uint8Array): ItemImageType | null {
  const at = (i: number, ...v: number[]) => v.every((x, k) => b[i + k] === x);
  if (b.length >= 8 && at(0, 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a)) return "image/png";
  if (b.length >= 3 && at(0, 0xff, 0xd8, 0xff)) return "image/jpeg";
  if (b.length >= 12 && at(0, 0x52, 0x49, 0x46, 0x46) && at(8, 0x57, 0x45, 0x42, 0x50)) return "image/webp";
  return null;
}
