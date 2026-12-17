// The opening stock screen's file path (ruling R45): the size/type check, the CSV / Excel reader, the column mapping and the template.
// OpeningEntry imports this module only when a file is chosen or the template is asked for, so none of it is in the page's first
// load (review C1, bundle budget). Browser-safe, no zod.
import { checkImportFile } from "../import-file";
import { readImportFile } from "../import-parser";
import { OPENING_HEADERS, buildOpeningTemplateCsv, openingTableToRows } from "./opening-import";
import type { OpeningKey } from "./opening-import";

export { buildOpeningTemplateCsv, checkImportFile };

/** The file's rows as the grid holds them, with the file line of each, or the problems that stop the read. */
export async function readOpeningFile(file: File) {
  return openingTableToRows(await readImportFile(file));
}

/** A template column's header in the screen's language (named in a missing / duplicate column message). */
export const openingHeader = (column: OpeningKey, locale: string): string => OPENING_HEADERS[column][locale === "en" ? 1 : 0];
