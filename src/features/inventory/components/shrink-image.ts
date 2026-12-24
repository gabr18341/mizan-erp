import { ITEM_IMAGE_AIM_BYTES, ITEM_IMAGE_MAX_BYTES, ITEM_IMAGE_SIDE, ITEM_THUMB_MAX_BYTES, ITEM_THUMB_SIDE } from "@/lib/inventory/item-image";

// A photo of an item made small ON THE DEVICE before it is sent (a phone's photo is 3 to 12 MB on a paid line). The drawing also leaves out what the file
// carried beside the picture (the place it was taken, the phone's name).

/** The size a picture is drawn at: its longest side at most `side`, never larger than it is. */
export function fitWithin(width: number, height: number, side: number): { width: number; height: number } {
  const k = Math.min(1, side / Math.max(width, height, 1));
  return { width: Math.max(1, Math.round(width * k)), height: Math.max(1, Math.round(height * k)) };
}

export type Encode = (type: string, quality: number) => Promise<Blob | null>;
const QUALITIES = [0.82, 0.7, 0.55, 0.4];

/** The first encoding small enough; else the smallest one if storage would take it. A browser that cannot write WebP answers PNG: then JPEG. */
export async function squeeze(encode: Encode, aim: number, max: number): Promise<Blob | null> {
  const first = await encode("image/webp", QUALITIES[0]);
  const type = first?.type === "image/webp" ? "image/webp" : "image/jpeg";
  let best: Blob | null = null;
  for (const q of QUALITIES) {
    const b = type === "image/webp" && q === QUALITIES[0] ? first : await encode(type, q);
    if (!b || b.type !== type) continue;
    if (b.size <= aim) return b;
    if (!best || b.size < best.size) best = b;
  }
  return best && best.size <= max ? best : null;
}

function draw(source: ImageBitmap, side: number): Encode {
  const { width, height } = fitWithin(source.width, source.height, side);
  const canvas = document.createElement("canvas");
  canvas.width = width;
  canvas.height = height;
  const g = canvas.getContext("2d");
  if (!g) return () => Promise.resolve(null);
  // JPEG has no transparency: a cut-out product stands on white, not on black
  g.fillStyle = "#fff";
  g.fillRect(0, 0, width, height);
  g.imageSmoothingQuality = "high";
  g.drawImage(source, 0, 0, width, height);
  return (type, quality) => new Promise((done) => canvas.toBlob(done, type, quality));
}

/** One picture at most `side` long, squeezed towards `aim` and never over `max` bytes, and its short side when it was made smaller (else null); null = not a picture this browser can read (or too large at any quality). */
export async function shrinkTo(file: Blob, side: number, aim: number, max: number): Promise<{ image: Blob; cutTo: number | null } | null> {
  const source = await createImageBitmap(file, { imageOrientation: "from-image" }).catch(() => null);
  if (!source) return null;
  try {
    const image = await squeeze(draw(source, side), aim, max), fit = fitWithin(source.width, source.height, side);
    return image && { image, cutTo: fit.width < source.width || fit.height < source.height ? Math.min(fit.width, fit.height) : null };
  } finally {
    source.close();
  }
}

/** The image (longest side 800, about 100 KB) and its thumbnail (96); null = not a picture this browser can read. */
export async function shrinkImage(file: Blob): Promise<{ image: Blob; thumb: Blob } | null> {
  const source = await createImageBitmap(file, { imageOrientation: "from-image" }).catch(() => null);
  if (!source) return null;
  try {
    const image = await squeeze(draw(source, ITEM_IMAGE_SIDE), ITEM_IMAGE_AIM_BYTES, ITEM_IMAGE_MAX_BYTES);
    const thumb = await squeeze(draw(source, ITEM_THUMB_SIDE), 6_000, ITEM_THUMB_MAX_BYTES);
    return image && thumb ? { image, thumb } : null;
  } finally {
    source.close();
  }
}
