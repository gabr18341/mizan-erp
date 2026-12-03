// Checks on a chosen import file before a single byte is read (T003 Task 9a, fix round 1): a 40 MB workbook would freeze a phone.
export const MAX_IMPORT_BYTES = 5 * 1024 * 1024;

export type FileProblem = { code: "too_large"; max: number } | { code: "wrong_type" } | { code: "empty" };

/** null when the file may be read. Only xlsx and csv are read (the old .xls is not). */
export function checkImportFile(file: { name: string; size: number }): FileProblem | null {
  if (!/\.(xlsx|csv)$/i.test(file.name)) return { code: "wrong_type" };
  if (file.size === 0) return { code: "empty" };
  if (file.size > MAX_IMPORT_BYTES) return { code: "too_large", max: MAX_IMPORT_BYTES / (1024 * 1024) };
  return null;
}
