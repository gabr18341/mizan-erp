import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { WarehousesManager } from "@/features/platform/components/WarehousesManager";
import type { WarehousesPreview } from "@/features/platform/components/WarehousesManager";
import { currentBranchId, documentBranchId } from "@/lib/branch/current-branch";
import { fail } from "@/lib/actions/result";
import { getTranslations } from "next-intl/server";
import { sampleRate } from "../../accounting-sample";
import { sampleShell } from "../../sample";
import { storeShell } from "../reports/preview-ctx";
import { sampleWarehouseRows } from "../../warehouses-sample";
import { BranchNote } from "@/components/BranchNote";
import { branchScope } from "@/lib/branch/list-scope";

type Sp = Record<string, string | string[] | undefined>;
const one = (v: string | string[] | undefined) => (Array.isArray(v) ? v[0] : v);

/**
 * The warehouses screen with sample data. ?as=store: a storekeeper limited to the Khartoum branch, who reads only (no settings.manage);
 * ?branch= the shell's current branch; ?empty=1 no warehouses; ?adding=1 the add dialog open; ?editing=<code> the edit dialog open;
 * ?error=duplicate|inactive the dialog shows that refusal; ?error=row shows the refusal of stopping the default warehouse in the page, ?error=stock|docs the refusal of stopping a warehouse that holds stock / has open documents, ?error=required (with ?editing=MAIN) the refusal of un-ticking the default.
 */
export default function WarehousesPreview({ searchParams }: PageProps<"/design/inventory/warehouses">) {
  return <Suspense fallback={null}><DesignGate><Body searchParams={searchParams} /></DesignGate></Suspense>;
}

async function Body({ searchParams }: { searchParams: Promise<Sp> }) {
  const sp = await searchParams;
  const t = await getTranslations("inventory.warehouses");
  const store = sp.as === "store";
  const shell = store ? storeShell : sampleShell;
  const all = sp.empty === "1" ? [] : sampleWarehouseRows;
  const warehouses = store ? all.filter((w) => shell.branches.some((b) => b.id === w.branchId)) : all;
  const current = currentBranchId(sp, shell.branches);
  const error = one(sp.error);
  const target = warehouses.find((w) => w.code === one(sp.editing)) ?? warehouses.find((w) => w.code === "MAIN");
  const preview: WarehousesPreview = {
    adding: sp.adding === "1",
    editing: sp.editing ? target?.id : undefined,
    dialogError: error === "duplicate" ? fail("DUPLICATE", { field: "code" }) : error === "inactive" ? fail("VALIDATION_FAILED", { errors: [{ field: "is_default_sales", code: "inactive" }] })
      : error === "required" ? fail("VALIDATION_FAILED", { errors: [{ field: "is_default_sales", code: "required" }] }) : undefined,
    rowError: error === "row" ? fail("VALIDATION_FAILED", { errors: [{ field: "is_default_sales", code: "inactive" }] })
      : error === "stock" ? fail("IN_USE", { field: "is_active", reason: "has_stock" })
      : error === "docs" ? fail("IN_USE", { field: "is_active", reason: "open_documents", documents: ["TRF-MAIN-0007", "ADJ-MAIN-0012"] }) : undefined,
  };
  return (
    <AppShell logos={shellLogos} data={shell} rate={sampleRate}>
      <Stack gap="lg">
        <PageHeader eyebrow={t("eyebrow")} title={t("title")} intro={t("intro")} />
        <BranchNote scope={branchScope(shell, sp, "/design/inventory/warehouses")} />
        <WarehousesManager companyId={shell.company.id} branches={shell.branches} warehouses={warehouses} canManage={shell.can.settings}
          current={current} defaultBranch={documentBranchId(current, shell.branches)} preview={preview} />
      </Stack>
    </AppShell>
  );
}
