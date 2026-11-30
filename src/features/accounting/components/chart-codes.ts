// Pure helpers of the chart of accounts dialog (no zod: this module ships to the browser).

/** Code = level: the parent's code plus exactly one digit (account_upsert enforces the same). */
export function codeFitsParent(code: string, parentCode: string | null): boolean {
  if (!/^[0-9]+$/.test(code)) return false;
  if (parentCode === null) return code.length === 1;
  return code.length === parentCode.length + 1 && code.startsWith(parentCode);
}

/** The first free code under a parent (parent code + 1..9), or null when the group already has nine children. */
export function suggestCode(parentCode: string, takenCodes: Iterable<string>): string | null {
  const taken = new Set(takenCodes);
  for (let d = 1; d <= 9; d++) {
    const c = `${parentCode}${d}`;
    if (!taken.has(c)) return c;
  }
  return null;
}
