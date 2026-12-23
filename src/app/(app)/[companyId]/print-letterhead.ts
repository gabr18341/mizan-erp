import { letterheadFrom } from "@/components/print-letterhead";
import type { Letterhead } from "@/components/print-letterhead";
import { sellerSnapshot } from "@/lib/print/company";
import type { BranchSource } from "@/lib/print/company";
import { platformService } from "@/features/platform/service";

/**
 * The company's letterhead for an in-app printed document or report (unified printing): its identity as it is now and its logo.
 *  - `seller`: the document's seller_snapshot. A document that keeps one (a purchase order, a payment voucher, a payroll run) prints the
 *    company as it was when the document was issued, the same as its share link does (T7-A1), never a tax number set later;
 *  - `branch`: the branch that issued it.
 */
export async function companyLetterhead(companyId: string, opts: { seller?: unknown; branch?: BranchSource } = {}): Promise<Letterhead> {
  const { company, logo } = await platformService.printLetterhead(companyId);
  return letterheadFrom(sellerSnapshot(opts.seller) ?? company, logo, { branch: opts.branch });
}

type ShellBranch = { id: string; nameAr: string; nameEn: string | null; city?: string | null };

/** The issuing branch as the letterhead prints it; nothing when the member does not see that branch. */
export function issuingBranch(branches: readonly ShellBranch[], id: string | null | undefined): BranchSource {
  const b = branches.find((x) => x.id === id);
  return b ? { name_ar: b.nameAr, name_en: b.nameEn, city: b.city } : null;
}
