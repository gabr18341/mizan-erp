import { readFileSync } from "node:fs";
import { ESLint } from "eslint";
import { describe, expect, it } from "vitest";

// The legacy allowlist (eslint-legacy-ui-files.json) is pinned here. It may only shrink: removing a file from the JSON is fine
// (then remove it here too); adding one makes this test fail, so a new file can never be exempted from the shared-component rule.
const PINNED = new Set([
  "src/app/(app)/[companyId]/CompanyShell.tsx",
  "src/app/(app)/[companyId]/accounting/accounts/page.tsx",
  "src/app/(app)/[companyId]/accounting/cash/page.tsx",
  "src/app/(app)/[companyId]/accounting/journals/[id]/page.tsx",
  "src/app/(app)/[companyId]/accounting/journals/new/page.tsx",
  "src/app/(app)/[companyId]/accounting/journals/page.tsx",
  "src/app/(app)/[companyId]/accounting/opening/page.tsx",
  "src/app/(app)/[companyId]/accounting/page.tsx",
  "src/app/(app)/[companyId]/accounting/periods/page.tsx",
  "src/app/(app)/[companyId]/accounting/reports/[report]/page.tsx",
  "src/app/(app)/[companyId]/accounting/reports/page.tsx",
  "src/app/(app)/[companyId]/accounting/taxes/page.tsx",
  "src/app/(app)/[companyId]/accounting/vouchers/page.tsx",
  "src/app/(app)/[companyId]/expense/page.tsx",
  "src/app/(app)/[companyId]/inventory/categories/page.tsx",
  "src/app/(app)/[companyId]/inventory/items/[id]/page.tsx",
  "src/app/(app)/[companyId]/inventory/items/import/page.tsx",
  "src/app/(app)/[companyId]/inventory/items/new/page.tsx",
  "src/app/(app)/[companyId]/inventory/items/page.tsx",
  "src/app/(app)/[companyId]/inventory/page.tsx",
  "src/app/(app)/[companyId]/inventory/price-lists/page.tsx",
  "src/app/(app)/[companyId]/inventory/units/page.tsx",
  "src/app/(app)/[companyId]/settings/branches/page.tsx",
  "src/app/(app)/[companyId]/settings/members/page.tsx",
  "src/app/(app)/[companyId]/settings/page.tsx",
  "src/app/(app)/[companyId]/settings/terminals/page.tsx",
  "src/app/(auth)/check-email/page.tsx",
  "src/app/(auth)/forgot-password/page.tsx",
  "src/app/(auth)/login/page.tsx",
  "src/app/(auth)/reset-password/page.tsx",
  "src/app/(auth)/signup/page.tsx",
  "src/app/admin/page.tsx",
  "src/app/auth/verify/page.tsx",
  "src/app/design/JournalPreview.tsx",
  "src/app/design/ReportPreview.tsx",
  "src/app/design/accounts/page.tsx",
  "src/app/design/expense/page.tsx",
  "src/app/design/inventory/categories/page.tsx",
  "src/app/design/inventory/import/page.tsx",
  "src/app/design/inventory/item-form/page.tsx",
  "src/app/design/inventory/items/page.tsx",
  "src/app/design/inventory/price-lists/page.tsx",
  "src/app/design/inventory/units/page.tsx",
  "src/app/design/members/page.tsx",
  "src/app/design/opening/page.tsx",
  "src/app/design/page.tsx",
  "src/app/design/periods/page.tsx",
  "src/app/design/vouchers/page.tsx",
  "src/app/error.tsx",
  "src/app/invite/[token]/page.tsx",
  "src/app/layout.tsx",
  "src/features/accounting/components/CashAccountsManager.tsx",
  "src/features/accounting/components/ChartOfAccounts.tsx",
  "src/features/accounting/components/ExpenseForm.tsx",
  "src/features/accounting/components/JournalEditor.tsx",
  "src/features/accounting/components/JournalList.tsx",
  "src/features/accounting/components/JournalView.tsx",
  "src/features/accounting/components/OpeningBalances.tsx",
  "src/features/accounting/components/OpeningWarning.tsx",
  "src/features/accounting/components/PeriodsManager.tsx",
  "src/features/accounting/components/PrintButton.tsx",
  "src/features/accounting/components/RateWidget.tsx",
  "src/features/accounting/components/RecentExpenses.tsx",
  "src/features/accounting/components/ReportFilters.tsx",
  "src/features/accounting/components/ReportView.tsx",
  "src/features/accounting/components/ReverseJournal.tsx",
  "src/features/accounting/components/TaxesManager.tsx",
  "src/features/accounting/components/VouchersManager.tsx",
  "src/features/inventory/components/CategoriesManager.tsx",
  "src/features/inventory/components/ItemForm.tsx",
  "src/features/inventory/components/ItemsImport.tsx",
  "src/features/inventory/components/ItemsList.tsx",
  "src/features/inventory/components/LookupResults.tsx",
  "src/features/inventory/components/PriceListsManager.tsx",
  "src/features/inventory/components/UnitsManager.tsx",
  "src/features/platform/components/AdminCompanies.tsx",
  "src/features/platform/components/BranchesManager.tsx",
  "src/features/platform/components/CheckEmailPanel.tsx",
  "src/features/platform/components/DashboardEmpty.tsx",
  "src/features/platform/components/ForgotPasswordForm.tsx",
  "src/features/platform/components/InviteAccept.tsx",
  "src/features/platform/components/LoginForm.tsx",
  "src/features/platform/components/MembersManager.tsx",
  "src/features/platform/components/OnboardingWizard.tsx",
  "src/features/platform/components/ResetPasswordForm.tsx",
  "src/features/platform/components/SignupForm.tsx",
  "src/features/platform/components/TerminalsList.tsx",
]);
const allowlist: string[] = JSON.parse(readFileSync("eslint-legacy-ui-files.json", "utf8"));

describe("shared-component lint rule: legacy allowlist", () => {
  it("only contains files that were already on the pinned list", () => {
    expect(allowlist.filter((f) => !PINNED.has(f))).toEqual([]);
  });
  it("lists only files that exist", () => {
    for (const f of allowlist) expect(() => readFileSync(f, "utf8"), f).not.toThrow();
  });
});

const lint = async (code: string, filePath: string) => {
  const eslint = new ESLint({ cwd: process.cwd() });
  const [res] = await eslint.lintText(code, { filePath });
  return res.messages.filter((m) => m.ruleId === "no-restricted-syntax");
};

describe("shared-component lint rule: new files", () => {
  const NEW = "src/features/inventory/components/BrandNewScreen.tsx";
  it("fails a new feature file that uses a raw button", async () => {
    const msgs = await lint("export const A = () => <button type=\"button\">x</button>;\n", NEW);
    expect(msgs.length).toBeGreaterThan(0);
  });
  it("fails raw input, select, textarea, table and dialog", async () => {
    for (const tag of ["input", "select", "textarea", "table", "dialog"]) {
      expect((await lint(`export const A = () => <${tag} />;\n`, NEW)).length, tag).toBeGreaterThan(0);
    }
  });
  it("fails className=\"mz-…\" in a new page file", async () => {
    const msgs = await lint("export default function P() { return <div className=\"mz-stack\">x</div>; }\n", "src/app/(app)/[companyId]/inventory/brand-new/page.tsx");
    expect(msgs.length).toBeGreaterThan(0);
  });
  it("passes a new file that composes shared components", async () => {
    const code = "import { Stack } from \"@/components/ui/layout\";\nexport const A = () => <Stack><p>x</p></Stack>;\n";
    expect(await lint(code, NEW)).toEqual([]);
  });
  it("does not apply to the shared library itself", async () => {
    expect(await lint("export const A = () => <button type=\"button\">x</button>;\n", "src/components/ui/Whatever.tsx")).toEqual([]);
  });
  it("does not stop a legacy file that is on the allowlist", async () => {
    expect(await lint("export const A = () => <button type=\"button\">x</button>;\n", allowlist[0])).toEqual([]);
  });
});
