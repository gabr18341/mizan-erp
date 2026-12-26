import { notFound } from "next/navigation";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { BranchesManager } from "@/features/platform/components/BranchesManager";
import { ReturnForm } from "@/features/purchases/components/ReturnForm";
import { documentPlace } from "@/lib/branch/document-default";
import { sampleShell } from "../../sample";

const companyId = sampleShell.company.id;
const branch = sampleShell.branches[0]!;

/** Forms that have no other preview, for e2e/slow-answers.spec.ts (T014-2 fix round 2): branches, purchase-return (a credit note, asked once more before it is sent). */
async function Body({ params }: { params: Promise<{ screen: string }> }) {
  const { screen } = await params;
  if (screen !== "branches" && screen !== "purchase-return") notFound();
  return (
    <AppShell logos={shellLogos} data={sampleShell}>
      {screen === "branches"
        ? <BranchesManager companyId={companyId} branches={sampleShell.branches.map((b) => ({ ...b, address: null, phone: null })) as never} />
        : <ReturnForm companyId={companyId} invoice={null} kind="price_credit" suppliers={[{ id: "a1111111-1111-4111-8111-111111111111", name: "شركة النيل للأغذية", code: "S1", currency: "SDG", isActive: true }] as never}
            branches={[{ id: branch.id, name: branch.nameAr }]} warehouses={[]} taxes={[]} defaultWarehouseId="" defaultBranchId={branch.id} place={documentPlace(sampleShell.branches, branch.id, "ar")} />}
    </AppShell>
  );
}

export default function FormsPreview({ params }: PageProps<"/design/forms/[screen]">) {
  return <Suspense fallback={null}><DesignGate><Body params={params} /></DesignGate></Suspense>;
}
