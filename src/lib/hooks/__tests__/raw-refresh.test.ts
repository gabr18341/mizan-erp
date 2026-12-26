import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { expect, it } from "vitest";

// After an action the page is read again with useSettledRefresh(): the buttons that depend on the state wait until the new one is on the screen
// (T014 defects 8 and 32; fix round 2, R6). These callers still use the plain router.refresh(). Most are forms that empty themselves or go to another
// page, saves whose button is the same before and after, and the auth pages. Some do have a button that follows the state and are the next to move:
// closing a period, cancelling a voucher, reversing a journal entry, a customer's opening, the admin's companies and subscription requests. The
// numbers may only go down: a new caller takes the hook.
const PINNED: Record<string, number> = {
  "components/LocaleToggle.tsx": 1,
  "features/accounting/components/ChartOfAccounts.tsx": 4,
  "features/accounting/components/ExpenseForm.tsx": 2,
  "features/accounting/components/JournalEditor.tsx": 3,
  "features/accounting/components/MappingsManager.tsx": 1,
  "features/accounting/components/OpeningBalances.tsx": 3,
  "features/accounting/components/PeriodsManager.tsx": 1,
  "features/accounting/components/RateWidget.tsx": 1,
  "features/accounting/components/ReverseJournalDialog.tsx": 1,
  "features/accounting/components/TaxesManager.tsx": 3,
  "features/accounting/components/VouchersManager.tsx": 3,
  "features/attachments/components/AttachmentsPanel.tsx": 1,
  "features/billing/components/AdminBilling.tsx": 6,
  "features/billing/components/SubscriptionPanel.tsx": 2,
  "features/hr/components/AttendanceToday.tsx": 1,
  "features/hr/components/EmployeeForm.tsx": 1,
  "features/hr/components/HrSettingsForm.tsx": 2,
  "features/hr/components/IdentityPanel.tsx": 1,
  "features/hr/components/PayPanel.tsx": 1,
  "features/inventory/components/CategoriesManager.tsx": 1,
  "features/inventory/components/ItemForm.tsx": 2,
  "features/inventory/components/ItemImageEditor.tsx": 2,
  "features/inventory/components/PriceListsManager.tsx": 1,
  "features/inventory/components/UnitsManager.tsx": 1,
  "features/inventory/components/settings/VoucherReasons.tsx": 1,
  "features/inventory/components/stock/OpeningEntry.tsx": 2,
  "features/inventory/components/stock/TransferEditor.tsx": 1,
  "features/inventory/components/stock/VoucherEditor.tsx": 2,
  "features/inventory/components/stock/WriteOffEditor.tsx": 1,
  "features/platform/components/AdminCompanies.tsx": 3,
  "features/platform/components/ApprovalPinSettings.tsx": 2,
  "features/platform/components/BranchesManager.tsx": 3,
  "features/platform/components/CompanyLogo.tsx": 2,
  "features/platform/components/CompanyProfile.tsx": 1,
  "features/platform/components/CompanySettings.tsx": 3,
  "features/platform/components/LoginForm.tsx": 1,
  "features/platform/components/PosEntry.tsx": 4,
  "features/platform/components/PrintSettings.tsx": 2,
  "features/platform/components/QuickButtonsEditor.tsx": 1,
  "features/platform/components/SignupForm.tsx": 1,
  "features/platform/components/TwoStep.tsx": 2,
  "features/platform/components/WarehousesManager.tsx": 1,
  "features/pos-review/components/IssueActions.tsx": 1,
  "features/purchases/components/PurchaseInvoiceForm.tsx": 1,
  "features/purchases/components/ShortagesToOrders.tsx": 1,
  "features/purchases/components/SupplierPaymentForm.tsx": 1,
  "features/purchases/components/SupplierQuickAdd.tsx": 1,
  "features/sales/components/CollectForm.tsx": 1,
  "features/sales/components/CustomerOpening.tsx": 3,
  "features/sales/components/CustomerQuickAdd.tsx": 2,
};
const files = (dir: string): string[] => readdirSync(dir).flatMap((f) => {
  const p = join(dir, f);
  return statSync(p).isDirectory() ? (f === "__tests__" ? [] : files(p)) : p.endsWith(".tsx") ? [p] : [];
});

it("no new plain refresh after an action, and none beyond the pinned ones", () => {
  const now = [...files("src/features"), ...files("src/components")]
    .map((f) => [f.replace(/^src\//, ""), readFileSync(f, "utf8").match(/router\.refresh\(/g)?.length ?? 0] as const).filter(([, n]) => n > 0);
  expect(now.filter(([f, n]) => n > (PINNED[f] ?? 0))).toEqual([]);
  // the list follows the code down
  expect(Object.entries(PINNED).filter(([f, n]) => (now.find(([g]) => g === f)?.[1] ?? 0) < n)).toEqual([]);
});
