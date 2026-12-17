import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { InventorySettings } from "@/features/inventory/components/settings/InventorySettings";
import type { MatrixCell } from "@/features/inventory/components/settings/InventorySettings";
import { myInventoryPermissions } from "@/features/inventory/components/settings/settings-data";
import { OVERRIDABLE } from "@/features/inventory/schemas";
import { sampleRate } from "../../accounting-sample";
import { sampleShell } from "../../sample";
import { reasonsWithoutAccounts, sampleReasonAccounts, sampleReasons } from "../../voucher-sample";
import { storeShell } from "../../inventory/reports/preview-ctx";

const ROLES = [
  { code: "branch_manager", name: "مدير فرع" }, { code: "cashier", name: "كاشير" }, { code: "storekeeper", name: "أمين مخزن" },
  { code: "accountant", name: "محاسب" }, { code: "external_accountant", name: "محاسب خارجي" }, { code: "hr", name: "موارد بشرية" },
];
const ALL = ROLES.map((r) => r.code);
const FOR: Record<string, string[]> = { "inventory.items.manage": ["branch_manager"], "inventory.prices.manage": ["branch_manager"] };
// the seeded defaults (cost view and price override for branch managers, discounts for branch managers) and two of the owner's changes
const DEFAULTS = new Set(["branch_manager:inventory.cost.view", "branch_manager:pos.price.override", "branch_manager:sales.discount.approve"]);
const OVERRIDES: Record<string, boolean> = { "branch_manager:inventory.items.manage": true, "branch_manager:inventory.cost.view": false, "accountant:inventory.cost.view": true };
const CELLS: MatrixCell[] = OVERRIDABLE.flatMap((p) => (FOR[p] ?? ALL).map((role) => {
  const k = `${role}:${p}`;
  const byDefault = DEFAULTS.has(k);
  const o = OVERRIDES[k];
  return { role, permission: p, byDefault, granted: o ?? byDefault, overridden: o !== undefined && o !== byDefault };
}));

/** The inventory settings section (T003 9c): the owner (default) changes; ?as=store a storekeeper reads (no roles table, switch off). */
export default function InventorySettingsPreview({ searchParams }: PageProps<"/design/settings/inventory">) {
  return <Suspense fallback={null}><DesignGate><Body searchParams={searchParams} /></DesignGate></Suspense>;
}

async function Body({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const sp = await searchParams;
  const store = sp.as === "store";
  const shell = store ? storeShell : sampleShell;
  const reasonsPreview = sp.reasonDialog === "edit" ? { editing: sampleReasons[1].id } : sp.reasonDialog === "new" ? { adding: "issue" as const }
    : sp.reasonError === "account" ? { editing: sampleReasons[0].id, dialogError: { ok: false as const, code: "VALIDATION_FAILED" as const, detail: { errors: [{ field: "account_id", code: "system_account" }] } } }
    : sp.reasonError === "row" ? { rowError: { ok: false as const, code: "INSUFFICIENT_PERMISSION" as const, detail: {} } } : undefined;
  return (
    <AppShell logos={shellLogos} data={shell} rate={sampleRate}>
      <InventorySettings reasonsPreview={reasonsPreview} data={{
        reasons: sp.reasons === "none" ? null : store ? reasonsWithoutAccounts(sampleReasons) : sampleReasons, reasonAccounts: sampleReasonAccounts, canManageReasons: !store,
        companyId: shell.company.id, isOwner: !store, negativeAllowed: sp.negative !== "off", mine: myInventoryPermissions(shell.can),
        matrix: store ? null : { roles: ROLES, permissions: [...OVERRIDABLE], cells: CELLS },
      }} />
    </AppShell>
  );
}
