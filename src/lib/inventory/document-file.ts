// The files attached to documents (T009, migration 20270123000023): what the bucket document-attachments accepts. Browser-safe, without zod. Beside
// item-image.ts, whose reading of a picture's first bytes it shares.
import { sniffImage } from "./item-image";
import type { ItemImageType } from "./item-image";

export const DOCUMENT_FILE_BUCKET = "document-attachments";
/** The bucket's file_size_limit, and the most live files of one document (document_attachment_add refuses more). */
export const DOCUMENT_FILE_MAX_BYTES = 2 * 1024 * 1024;
export const DOCUMENT_FILES_MAX = 5;
/** A picture is drawn at most this long, and squeezed towards this size: small on a paid line, and the small print of an invoice stays readable. */
export const DOCUMENT_IMAGE_SIDE = 1600;
/** A picture made smaller whose short side is now under this can no longer be read (a tall screenshot): said before it is added. */
export const DOCUMENT_IMAGE_READABLE = 600;
export const DOCUMENT_IMAGE_AIM_BYTES = 450_000;
/** What the file chooser offers (.pdf too: a phone may give a PDF without a type). */
export const DOCUMENT_FILE_ACCEPT = "image/*,application/pdf,.pdf";

export type DocumentFileType = ItemImageType | "application/pdf";
const EXT: Record<DocumentFileType, string> = { "image/webp": "webp", "image/jpeg": "jpg", "image/png": "png", "application/pdf": "pdf" };
export const documentFileExtension = (type: DocumentFileType): string => EXT[type];

/** What a file is by its first bytes, whatever it calls itself; null = none of the four. */
export function sniffDocumentFile(b: Uint8Array): DocumentFileType | null {
  if (b.length >= 5 && b[0] === 0x25 && b[1] === 0x50 && b[2] === 0x44 && b[3] === 0x46 && b[4] === 0x2d) return "application/pdf"; // %PDF-
  return sniffImage(b);
}

/** The name kept beside the file: one line without control or direction characters, at most 200; its ending is the stored kind's (a photo leaves as WebP). */
export function documentFileName(name: string, type: DocumentFileType): string {
  const clean = name.replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]/g, " ").replace(/\s+/g, " ").trim();
  const base = clean.replace(/\.[A-Za-z0-9]{1,5}$/, "").trim().slice(0, 190).trim();
  return `${base || "file"}.${EXT[type]}`;
}

/** 850 KB, 1.4 MB: a size in Latin digits. */
export const fileSizeText = (bytes: number): string => (bytes >= 1_000_000 ? `${(bytes / 1_048_576).toFixed(1)} MB` : `${Math.max(1, Math.round(bytes / 1024))} KB`);
