import { NextIntlClientProvider, createTranslator } from "next-intl";
import { NextRequest } from "next/server";
import { renderToStaticMarkup } from "react-dom/server";
import { isValidElement } from "react";
import type { ReactElement, ReactNode } from "react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import { changeHref, changeWord, toView } from "@/lib/inventory/reports";
import type { ValueChange } from "@/lib/inventory/reports";

// «تغيّر في التكلفة بلا حركة» on the item card (T013 PR 5b): the words of each source and undo, the page, and the file.
const svc = vi.hoisted(() => ({ csv: vi.fn(), shellData: vi.fn() }));
vi.mock("next-intl/server", () => ({ getLocale: async () => "ar", getTranslations: async (ns?: string) => createTranslator({ locale: "ar", messages: ar, namespace: ns as never }) }));
vi.mock("next/navigation", () => ({ notFound: () => {}, redirect: () => {}, useRouter: () => ({}), usePathname: () => "/", useSearchParams: () => new URLSearchParams() }));
vi.mock("@/features/inventory/service", () => ({ reportService: svc, stockService: { warehousesWithInactive: async () => [] }, inventoryService: { currentUserId: async () => "me", listCategories: async () => [] } }));
vi.mock("@/features/platform/service", () => ({ platformService: { shellData: svc.shellData } }));
import { GET } from "@/app/api/inventory/reports/[report]/route";
import { ReportScreenView } from "../components/reports/views-reports";

const C = "cccccccc-0000-4000-8000-000000000001";
const change = (o: object) => ({ date: "2026-12-28", source_type: "expense_distribution", undo: false, amount: 30000, avg_before: 33840, avg_after: 34840, number: "EXD-1", source_id: "d1", invoice_id: "i1", ...o });
const answer = (o: object = {}) => ({ item: { id: "x", code: "FRA", name_ar: "صنف أ", base_unit: "قطعة" }, from: "2026-01-01", to: "2026-12-31", opening: { qty: 0 }, totals: { in: 1, out: 0, closing: 1 }, cost_visible: true, truncated: false, next: null,
  rows: [{ move_id: "m1", move_date: "2026-12-27T08:00:00Z", move_type: "purchase", warehouse_code: "W", qty: 1, balance: 1, source_type: "receipt_note", source_id: "n1", cost_amount: 5 }], ...o });
const word = (source_type: string, undo = false, number: string | null = "EXD-1") => createTranslator({ locale: "ar", messages: ar, namespace: "inventoryCost.reports" })(`change.${changeWord({ sourceType: source_type, undo })}`, { number: number ?? "" }).trim();
async function draw(node: ReactNode | Promise<ReactNode>): Promise<ReactNode> {
  const n = await node;
  if (Array.isArray(n)) return Promise.all(n.map((c) => draw(c as ReactNode))) as never;
  if (!isValidElement(n)) return n;
  const { type, props } = n as ReactElement<{ children?: ReactNode }>;
  if (typeof type === "function" && type.constructor.name === "AsyncFunction") return draw((type as (p: unknown) => Promise<ReactNode>)(props));
  return props.children === undefined ? n : { ...n, props: { ...props, children: await draw(props.children) } } as never;
}
const page = async (raw: object, costView = true, warehouseId?: string) => (renderToStaticMarkup(<NextIntlClientProvider locale="ar" messages={ar} timeZone="UTC">{await draw(<ReportScreenView kind="item-card" ctx={{ companyId: C, companyName: "x", locale: "ar", costView, branchId: null, scopeLabel: "x", path: "/p", search: "" } as never} query={{ itemCode: "FRA", warehouseId }} errors={{}}
  read={{ status: "ok", view: toView("item-card", raw, costView) } as never} warehouses={[]} categories={[]} nextHref={null} firstHref={null} csvHref="/f" letterhead={{ company: { title: "بقالة", branch: [], contact: [] }, logo: null, labels: {} } as never} />)}</NextIntlClientProvider>));
beforeEach(() => { svc.shellData.mockResolvedValue({ company: { id: C }, branches: [], can: { inventory: true, costView: true } }); });

it("the words of each source and of its undo, without a number too; a source the app does not know", () => {
  expect([word("expense_distribution"), word("expense_distribution", true), word("purchase_claim"), word("purchase_claim", true), word("purchase_return")]).toEqual(["وُزّع مصروف EXD-1", "أُلغي توزيع EXD-1", "شحن كمية ناقصة، المطالبة EXD-1", "أُلغيت المطالبة EXD-1", "خصم من المورد EXD-1"]);
  expect([word("expense_distribution", false, null), word("something_new"), word("purchase_return", true)]).toEqual(["وُزّع مصروف", "تغيّرت التكلفة", "تغيّرت التكلفة"]);
  const c = { sourceId: "d1", invoiceId: "i1" } as ValueChange;
  expect(["expense_distribution", "purchase_claim", "purchase_return"].map((sourceType) => changeHref("c", { ...c, sourceType }))).toEqual(["/c/purchases/invoices/i1", "/c/purchases/claims/d1", "/c/purchases/returns/d1"]);
  expect(changeHref("c", { ...c, sourceId: null, sourceType: "purchase_claim" })).toBeNull();
});
describe("the card", () => {
  it("shows them apart from the moves, for who sees costs; nothing when there are none", async () => {
    const html = (await page(answer({ value_changes: [change({}), change({ source_type: "purchase_return", amount: -125, avg_before: 110, avg_after: 97.5307692308, number: "PRT-1" })] }))).replace(/<[^>]*>/g, " ");
    for (const x of ["تغيّر في التكلفة بلا حركة", "وُزّع مصروف EXD-1", "30,000.00", "33,840", "34,840", "خصم من المورد PRT-1", "-125.00", "97.5308"]) expect(html).toContain(x);
    expect(html).not.toContain("التكلفة واحدة لكل المخازن");
    expect(await page(answer({ value_changes: [change({})] }), true, "w1")).toContain("التكلفة واحدة لكل المخازن.");
    expect(await page(answer())).not.toContain("تغيّر في التكلفة");
    expect(await page(answer({ value_changes: [change({})] }), false)).not.toMatch(/تغيّر في التكلفة|30,000/);   // whatever the answer held
  });
  it("its file: after the moves an empty line, then the changes under their own headings", async () => {
    const file = async (raw: object) => { svc.csv.mockResolvedValue({ status: "ok", view: toView("item-card", raw, true), capped: false });
      const res = await GET(new NextRequest(`https://app.example/api/inventory/reports/item-card?company=${C}&format=csv&item=FRA`), { params: Promise.resolve({ report: "item-card" }) } as never); return new TextDecoder().decode(await res.arrayBuffer()).split("\r\n"); };
    const l = await file(answer({ value_changes: [change({})] })), at = l.indexOf("التاريخ,ما حدث,المبلغ,المتوسط قبله,المتوسط بعده");
    expect(at).toBeGreaterThan(4); expect(l[at - 1].replaceAll(",", "")).toBe(""); expect(l[at + 1]).toBe("28/12/2026,وُزّع مصروف EXD-1,30000,33840,34840");
    expect((await file(answer())).join()).not.toContain("ما حدث");
  });
});
