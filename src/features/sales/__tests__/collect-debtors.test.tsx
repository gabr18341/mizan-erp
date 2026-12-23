import { expect, it, vi } from "vitest";

vi.mock("@/lib/supabase/server", async () => (await import("@/lib/print/__tests__/paper")).mocks.supabase);
vi.mock("next-intl/server", async () => (await import("@/lib/print/__tests__/paper")).mocks.intlServer);
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), ...(await import("@/lib/print/__tests__/paper-intl")).intl }));
vi.mock("next/navigation", async () => (await import("@/lib/print/__tests__/paper")).mocks.navigation);
vi.mock("@/app/(app)/[companyId]/shell-data", async () => (await import("@/lib/print/__tests__/paper")).mocks.shell);
type Debtor = { id: string; label: string; code?: string; keywords?: string };
const shown = vi.hoisted(() => ({ debtors: [] as { id: string; label: string; code?: string; keywords?: string }[] }));
vi.mock("../components/CollectForm", () => ({ CollectForm: (p: { debtors: Debtor[] }) => { shown.debtors = p.debtors; return null; } }));

import CollectPage from "@/app/(app)/[companyId]/sales/collect/page";
import { sampleShell } from "@/app/design/sample";
import { filterOptions } from "@/components/ui/search-select-model";
import { at, db, reset, route } from "@/lib/print/__tests__/paper";

const C = "33333333-3333-4333-8333-333333333333";
const id = (n: number) => `cccccccc-0000-4000-8000-${String(n).padStart(12, "0")}`;

it("T009: every debtor shown is found by his numbers and English name, a stopped one and one past the pickers' first 2,000 too", async () => {
  reset();
  at.shell = { ...sampleShell, can: new Proxy({}, { get: () => true }) };
  const n = 450; // more than two reads of 200
  db.tables = { cash_accounts: [], customers: Array.from({ length: n }, (_, i) => ({ id: id(i), company_id: C, name: `زبون ${i}`, name_en: i === 7 ? "Nile Trading" : null, is_active: i !== 449, is_cash_customer: false,
    phone: `+2499120${String(i).padStart(5, "0")}`, phone2: null, whatsapp: i === 449 ? "+249999888777" : null })) };
  db.rpc.report_ar_aging = { rows: Array.from({ length: n }, (_, i) => ({ customer_id: id(i), name: `زبون ${i}`, code: `C-${i}`, currency: "SDG", balance: i === 3 ? 0 : 100, items: [] })), truncated: false };
  expect((await route(CollectPage, { companyId: C })).errors).toEqual([]);
  expect(shown.debtors).toHaveLength(n - 1);
  const options = shown.debtors.map((d) => ({ value: d.id, label: d.label, hint: d.code, keywords: d.keywords }));
  const found = (q: string) => filterOptions(options, q).map((o) => o.value);
  expect(found("٠٩٩٩٨٨٨٧٧٧")).toEqual([id(449)]); // stopped
  expect(found("0912000430")).toEqual([id(430)]);
  expect(found("nile trading")).toEqual([id(7)]);
});
