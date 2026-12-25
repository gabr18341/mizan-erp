import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import type { ReactNode } from "react";
import { Alert } from "@/components/ui/Alert";
import { NoPrint, Stack } from "@/components/ui/layout";
import { DocumentSlips } from "@/features/inventory/components/slips/DocumentSlips";
import { stockService } from "@/features/inventory/service";
import { errorMessage } from "@/lib/actions/error-message";
import { currentBranchId } from "@/lib/branch/current-branch";
import { getShell } from "./shell-data";

type Sp = Record<string, string | string[] | undefined>;

/**
 * A document's page with its stock slips under it (T011). They stream in after the page (the document never waits for them); a document that moved
 * nothing yet, and a member without the inventory area, get nothing. The frame is the same before and after the posting, so the page's own state (its
 * «posted» message) outlasts it. `moved`: false = nothing to ask for (a draft).
 */
export function WithSlips({ companyId, sp, sourceId, moved, children }: { companyId: string; sp: Sp; sourceId: string; moved: boolean; children: ReactNode }) {
  return (
    <Stack gap="lg">
      {children}
      <Suspense fallback={null}>{moved ? <Slips companyId={companyId} sp={sp} sourceId={sourceId} /> : null}</Suspense>
    </Stack>
  );
}

async function Slips({ companyId, sp, sourceId }: { companyId: string; sp: Sp; sourceId: string }) {
  const shell = await getShell(companyId);
  if (!shell?.can.inventory) return null;
  const res = await stockService.slips(companyId, { sourceId, limit: 100 });
  if (!res.ok) {
    const te = await getTranslations("errors");
    return <NoPrint><Alert tone="warning">{errorMessage(te, res) ?? te("UNKNOWN")}</Alert></NoPrint>;
  }
  return <DocumentSlips companyId={companyId} branch={currentBranchId(sp, shell.branches)} slips={res.data.rows} />;
}
