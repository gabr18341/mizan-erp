import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { SupplierPaymentForm } from "@/features/purchases/components/SupplierPaymentForm";
import { documentPlace } from "@/lib/branch/document-default";
import { sampleShell } from "../sample";

const SUPPLIER = "a1111111-1111-4111-8111-111111111111";
const invoice = { kind: "invoice" as const, invoice_id: "b1111111-1111-4111-8111-111111111111", number: "PUR-MAIN-000117", supplier_invoice_no: null, credit_id: null, reference: null,
  doc_date: "2026-12-20", due_date: "2027-01-19", effective_due_date: "2027-01-19", currency: "SDG" as const, open: 1000000, owed: 1000000 };

async function Payment() {
  const t = await getTranslations("purchases.pay");
  const branch = sampleShell.branches[0]!;
  return (
    <Stack gap="lg">
      <PageHeader title={t("title")} intro={t("intro")} />
      <SupplierPaymentForm companyId={sampleShell.company.id} suppliers={[{ id: SUPPLIER, label: "شركة النيل للأغذية", currency: "SDG" }]} place={documentPlace(sampleShell.branches, branch.id, "ar")}
        boxes={[{ id: "c1111111-1111-4111-8111-111111111111", name: "الخزينة الرئيسية", kind: "cash", currency: "SDG", branchId: branch.id }]} initialSupplier={SUPPLIER} initialItems={[invoice]} />
    </Stack>
  );
}

/** «سداد مورد» with one open debt of 1,000,000: the question about a payment above it (e2e/supplier-overpay.spec.ts writes the action's answers). */
export default function SupplierPaymentPreview() {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AppShell logos={shellLogos} data={sampleShell}><Payment /></AppShell>
      </DesignGate>
    </Suspense>
  );
}
