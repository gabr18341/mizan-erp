// Paste parser of the opening balances screen (no zod: this module ships to the browser).

export type OpeningTextRow = { accountCode: string; branch?: string; debit: string; credit: string };

/**
 * Parses pasted opening rows: one row per line, cells split by tab, comma or semicolon:
 * account code, branch code (optional), debit, credit. Thousands separators inside numbers must not be commas
 * when commas separate cells, so tab-separated text (pasted from a spreadsheet) is preferred.
 */
export function parseOpeningText(textIn: string): OpeningTextRow[] {
  return textIn
    .split(/\r?\n/)
    .map((l) => l.trim())
    .filter((l) => l !== "")
    .map((line) => {
      const cells = (line.includes("\t") ? line.split("\t") : line.split(/[;,]/)).map((c) => c.trim());
      const [accountCode = "", branch = "", debit = "", credit = ""] = cells;
      return { accountCode, branch: branch || undefined, debit, credit };
    });
}
