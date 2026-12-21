import { letterheadFrom } from "@/components/print-letterhead";
import type { Letterhead } from "@/components/print-letterhead";
import type { BranchSource } from "@/lib/print/company";
import { platformService } from "@/features/platform/service";

/** The company's letterhead for an in-app printed document or report: its identity as it is now and its logo (unified printing). */
export async function companyLetterhead(companyId: string, branch?: BranchSource): Promise<Letterhead> {
  const { company, logo } = await platformService.printLetterhead(companyId);
  return letterheadFrom(company, logo, { branch });
}
