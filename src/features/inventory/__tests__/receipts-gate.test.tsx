import path from "node:path";
import { isValidElement } from "react";
import type { ReactElement, ReactNode } from "react";
import { beforeEach, describe, expect, it, vi } from "vitest";

const at = vi.hoisted(() => ({ can: {} as Record<string, boolean>, asked: [] as string[] }));
vi.mock("next-intl/server", () => ({ getLocale: async () => "ar", getTranslations: async () => Object.assign((k: string) => k, { rich: (k: string) => k }) }));
vi.mock("next/navigation", () => ({ notFound: () => { throw new Error("not found"); } }));
vi.mock("@/app/(app)/[companyId]/shell-data", () => ({ getShell: async () => ({ can: at.can, branches: [], allBranches: true, company: { id: "c", name: "c" } }) }));
vi.mock("@/app/(app)/[companyId]/print-letterhead", () => ({ companyLetterhead: async () => ({}) }));
const read = (name: string, data: unknown) => async () => { at.asked.push(name); return data; };
vi.mock("@/features/inventory/service", () => ({ askUnreceived: read("list", { refused: { item: "noItem" }, query: {}, raw: {}, filtered: false, filters: {}, warehouses: [] }),
  stockService: { me: async () => null, people: async () => [], slips: read("slips", { ok: true, data: { rows: [] } }), receiptNote: read("note", null), receiptLoad: read("load", { ok: false, code: "NOT_FOUND" }), companyDay: async () => ({ today: "2027-01-05" }) } }));
vi.mock("@/features/purchases/service", () => ({ purchasesService: { suppliers: async () => [] } }));
vi.mock("@/features/sales/service", () => ({ salesService: { usdRate: async () => null } }));
import { NoPermission } from "@/components/NoPermission";

type Can = Record<string, boolean>;

// The receipts' pages ask who the member is before they read anything (T013, P1-1): the list, the form, a note and the papers printed together.
const ROOT = "src/app/(app)/[companyId]/inventory/receipts";
const ID = "aaaaaaaa-0000-4000-8000-000000000001";
async function refused(page: string): Promise<boolean> {
  const Page = ((await import(/* @vite-ignore */ path.resolve(ROOT, page, "page.tsx"))) as { default: (p: unknown) => ReactElement<{ children: ReactElement }> }).default;
  const body = Page({ params: Promise.resolve({ companyId: "c", id: ID }), searchParams: Promise.resolve({ invoice: ID }) }).props.children;
  const out = await (body.type as (p: unknown) => Promise<ReactNode>)(body.props).catch((e: Error) => { if (e.message !== "not found") throw e; return null; });
  return isValidElement(out) && out.type === NoPermission;
}
beforeEach(() => { at.asked = []; });

describe("the receipts' pages", () => {
  it.each(["", "print", "[id]"])("«%s»: who receives, or who reads purchases with their cost; nothing is read for anyone else", async (page) => {
    for (const can of [{ inventory: true }, { inventory: true, purchaseInvoice: true }, { inventory: true, costView: true, deliveryPost: true }, { goodsReceiptPost: true }] as Can[]) {
      at.can = can;
      expect(await refused(page), JSON.stringify(can)).toBe(true);
    }
    expect(at.asked).toEqual([]);
    for (const can of [{ inventory: true, goodsReceiptPost: true }, { inventory: true, costView: true, purchaseOrder: true }] as Can[]) { at.can = can; expect(await refused(page), JSON.stringify(can)).toBe(false); }
    expect(at.asked.length).toBe(2);
  });
  it("«new»: only who may receive", async () => {
    at.can = { inventory: true, costView: true, purchaseInvoice: true };
    expect(await refused("new")).toBe(true);
    expect(at.asked).toEqual([]);
    at.can = { inventory: true, goodsReceiptPost: true };
    expect(await refused("new")).toBe(false);
  });
});
