// What a document's form holds when nothing is wrong, apart from the words of the refusals (doc-errors.ts): a form may load those only when it is refused (P2-19).
import type { ActionResult } from "@/lib/actions/result";

export type DocErrors = { form: string | null; fields: Record<string, string>; lines: Record<number, string>; rows: Record<number, Record<string, string>>;
  /** the server's refusal the form sentence says: its fix action travels with it (nav N3, ErrorAlert `refusal`) */
  refusal?: ActionResult<unknown> | null };
export const NO_ERRORS: DocErrors = { form: null, fields: {}, lines: {}, rows: {} };
