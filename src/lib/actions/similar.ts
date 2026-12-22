import type { Warning } from "./result";

export type SimilarField = "tax_number" | "commercial_registration";
const FIELD: Readonly<Record<string, SimilarField | undefined>> = { TAX_NUMBER_IN_USE: "tax_number", COMMERCIAL_REGISTRATION_IN_USE: "commercial_registration" };

/**
 * What a REPEATED create says of a number another customer or supplier holds: the field alone. The database keeps no name of the other party
 * (create_requests, 20270122000007 E), since who repeats the press may no longer be allowed to see him; the first answer names him.
 */
export function similarFields(replayed: boolean, warnings: readonly Warning[] | undefined): SimilarField[] {
  if (!replayed) return [];
  return (warnings ?? []).flatMap((w) => {
    const field = FIELD[w.code];
    return field && (w.detail as { party_id?: unknown } | undefined)?.party_id === undefined ? [field] : [];
  });
}

/** The same through the address of the record's page (?similar=): known fields only, each once. */
export const similarParam = (value: string | string[] | undefined): SimilarField[] =>
  typeof value === "string" ? [...new Set(value.split(","))].filter((x): x is SimilarField => x === "tax_number" || x === "commercial_registration") : [];
