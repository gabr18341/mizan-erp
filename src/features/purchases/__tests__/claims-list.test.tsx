import { createTranslator } from "next-intl";
import type { ReactElement } from "react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import { restDouble } from "@/lib/branch/__tests__/rest-double";
import { walk } from "@/lib/__tests__/form-driver";

const db = vi.hoisted(() => ({ client: null as unknown }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => db.client }));
vi.mock("next-intl/server", () => ({ getTranslations: async (namespace: string) => createTranslator({ locale: "ar", messages: ar, namespace: namespace as never }), getLocale: async () => "ar" }));
vi.mock("../actions", () => ({}));
const { purchasesService } = await import("../service");
const { ClaimsBySupplier } = await import("../components/ClaimsView");

// More claims than a page shows: the total of a supplier counts them all, and the page says that it shows a part.
const C = "c";
const claim = (i: number, over: object = {}) => ({ id: `k${String(i).padStart(5, "0")}`, company_id: C, number: `CLM-${i}`, status: "open", branch_id: i % 2 ? "A" : "B", supplier_id: "s", invoice_id: "i", claim_date: "2027-01-01", created_at: `2027-01-01T00:00:${i}`, currency: "SDG",
  goods_amount: 10, freight_amount: 0, tax_amount: 1.7, open_amount: 10, open_tax: 1.7, party_snapshot: null, client_request_id: `r${i}`, cancel_request_id: null, ...over });
beforeEach(() => {
  db.client = restDouble({ purchase_claims: [...Array.from({ length: 1250 }, (_, i) => claim(i)), claim(9001, { status: "cancelled" }), claim(9002, { status: "settled", open_amount: 0, open_tax: 0 })],
    suppliers: [{ id: "s", company_id: C, name: "شركة الحبوب" }], purchase_invoices: [{ id: "i", company_id: C, number: "PUR-1" }], purchase_claim_settlements: [] }).client;
});

describe("the claims of a page", () => {
  it("1,250 open: 200 are shown, and what is open counts every one, a cancelled one not", async () => {
    const list = await purchasesService.claims(C, { open: true, branchId: null });
    expect([list.rows.length, list.total]).toEqual([200, 1250]);
    expect(list.open).toEqual({ "s:SDG": { amount: "12500.00", tax: "2125.00" } });
    expect((await purchasesService.claims(C, { open: true, branchId: "A" })).open).toEqual({ "s:SDG": { amount: "6250.00", tax: "1062.50" } });
    const all = await purchasesService.claims(C, { open: false, branchId: null });
    expect([all.total, all.open["s:SDG"].amount]).toEqual([1252, "12500.00"]);
  });
  it("the page says that it shows a part; a page that shows them all says nothing", async () => {
    const words = async (total: number) => {
      const list = await purchasesService.claims(C, { open: true, branchId: null });
      const page = await ClaimsBySupplier({ companyId: C, branch: null, userId: null, today: "2027-01-02", canAct: false, ...list, total }) as ReactElement;
      return [...walk(page)].map((e) => e.props.children).filter((x) => typeof x === "string");
    };
    expect(await words(1250)).toContain("تظهر هنا 200 مطالبة من 1250. المفتوح على كل مورد محسوب من كل مطالباته المفتوحة.");
    expect((await words(200)).some((x) => String(x).startsWith("تظهر هنا"))).toBe(false);
  });
});
