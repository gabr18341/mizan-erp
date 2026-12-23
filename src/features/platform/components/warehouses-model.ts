// Pure helpers of the warehouses screen (no React, no server code).
import type { ActionResult } from "@/lib/actions/result";
import type { BranchRow, WarehouseRow } from "@/types/platform";

/** warehouse_upsert's code rule: 1-20 Latin letters, digits, underscore, hyphen (the input's `pattern`, which is anchored by the browser). */
export const CODE_PATTERN = "[A-Za-z0-9_\\-]{1,20}";

type BranchRef = Pick<BranchRow, "id" | "code" | "nameAr" | "nameEn" | "isActive">;
export type WarehouseGroup = { branch: BranchRef; warehouses: WarehouseRow[] };

/**
 * The list grouped by branch, in the shell's branch order; a branch without warehouses still gets its (empty) group so the screen can
 * invite adding one. `current` is the shell's current branch (R42): when it names a listed branch only that group is returned; an
 * unknown id is ignored, never trusted. A warehouse whose branch the shell does not list is kept, in a group of its own at the end.
 */
export function groupByBranch(branches: readonly BranchRef[], warehouses: readonly WarehouseRow[], current: string | null): WarehouseGroup[] {
  const groups: WarehouseGroup[] = branches.map((branch) => ({ branch, warehouses: warehouses.filter((w) => w.branchId === branch.id) }));
  const known = new Set(branches.map((b) => b.id));
  for (const id of new Set(warehouses.map((w) => w.branchId).filter((b) => !known.has(b)))) {
    groups.push({ branch: { id, code: "", nameAr: "", nameEn: null, isActive: true }, warehouses: warehouses.filter((w) => w.branchId === id) });
  }
  return current && branches.some((b) => b.id === current) ? groups.filter((g) => g.branch.id === current) : groups;
}

/** The RPC's DUPLICATE answer about the code: the shared sentence says «another item», so this screen words it itself. */
export function isDuplicateCode(result: ActionResult<unknown> | undefined): boolean {
  if (!result || result.ok || result.code !== "DUPLICATE") return false;
  const field = (result.detail as { field?: string } | undefined)?.field;
  return field === undefined || field === "code";
}

export type WarehouseForm = { code: string; nameAr: string; nameEn: string; address?: string; isDefaultSales: boolean; isActive: boolean };
/**
 * An edit sends only what the person changed (M3): a snapshot that is stale for a field nobody touched can never take back another
 * session's change to it. The English name is cleared with null; an empty result means nothing changed (the dialog just closes).
 */
export function changedWarehouseFields(row: Pick<WarehouseRow, "code" | "nameAr" | "nameEn" | "address" | "isDefaultSales" | "isActive">, form: WarehouseForm):
  { code?: string; nameAr?: string; nameEn?: string | null; address?: string | null; isDefaultSales?: boolean; isActive?: boolean } {
  const out: ReturnType<typeof changedWarehouseFields> = {};
  const code = form.code.trim();
  const nameAr = form.nameAr.trim();
  const nameEn = form.nameEn.trim() === "" ? null : form.nameEn.trim();
  if (code !== row.code) out.code = code;
  if (nameAr !== row.nameAr) out.nameAr = nameAr;
  if (nameEn !== (row.nameEn ?? null)) out.nameEn = nameEn;
  if (form.address !== undefined && (form.address.trim() || null) !== (row.address ?? null)) out.address = form.address.trim() || null;
  if (form.isDefaultSales !== row.isDefaultSales) out.isDefaultSales = form.isDefaultSales;
  if (form.isActive !== row.isActive) out.isActive = form.isActive;
  return out;
}
