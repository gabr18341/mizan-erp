import { letterheadFrom } from "@/components/print-letterhead";
import type { Letterhead } from "@/components/print-letterhead";
import { sellerSnapshot } from "@/lib/print/company";
import { platformService } from "@/features/platform/service";

/**
 * The company's letterhead for an in-app printed document or report (unified printing): its identity as it is now and its logo.
 *  - `seller`: the document's seller_snapshot. A document that keeps one (a purchase order, a payment voucher, a payroll run) prints the
 *    company as it was when the document was issued, the same as its share link does (T7-A1), never a tax number set later;
 *  - `branchId`: the branch that issued it, printed as on its share link.
 */
export async function companyLetterhead(companyId: string, opts: { seller?: unknown; branchId?: string | null } = {}): Promise<Letterhead> {
  const { company, logo, branch } = await platformService.printLetterhead(companyId, opts.branchId);
  return letterheadFrom(sellerSnapshot(opts.seller) ?? company, logo, { branch });
}
