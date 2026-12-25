import { NextRequest } from "next/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const svc = vi.hoisted(() => ({ shell: null as unknown, user: "me" as string | null }));
vi.mock("@/lib/supabase/server", async () => (await import("@/lib/print/__tests__/paper")).mocks.supabase);
vi.mock("next-intl/server", async () => (await import("@/lib/print/__tests__/paper")).mocks.intlServer);
vi.mock("next-intl", async (real) => ({ ...(await real<object>()), ...(await import("@/lib/print/__tests__/paper-intl")).intl }));
vi.mock("next/navigation", async () => (await import("@/lib/print/__tests__/paper")).mocks.navigation);
vi.mock("@/app/(app)/[companyId]/shell-data", () => ({ getShell: async () => svc.shell }));
vi.mock("@/features/platform/service", () => ({ platformService: { shellData: async () => svc.shell } }));

import ListPage from "@/app/(app)/[companyId]/inventory/slips/page";
import { sampleShell } from "@/app/design/sample";
import { sampleSlips } from "@/app/design/slips-sample";
import { sampleNames } from "@/app/design/stock-sample";
import { SLIPS_EXPORT_CAP } from "@/features/inventory/export";
import { inventoryService } from "@/features/inventory/service";
import { at, db, reset, route, text } from "@/lib/print/__tests__/paper";
import type { Json } from "@/types/database";
import { GET } from "../route";

// The Excel (CSV) file of the stock slips list (T011): the page's rows under the page's filters, and a value only when the RPC gave one.
const C = sampleShell.company.id;
const get = (qs = "") => GET(new NextRequest(`https://app.example/api/inventory/slips/export?company=${C}${qs}`));
const lines = async (res: Response) => new TextDecoder("utf-8", { ignoreBOM: true }).decode(await res.arrayBuffer()).split("\r\n");
const asked = () => db.asked.filter((a) => a.name === "report_stock_slips").map((a) => a.args.p_filters as Record<string, unknown>);

beforeEach(() => {
  reset();
  svc.shell = sampleShell;
  vi.spyOn(inventoryService, "currentUserId").mockImplementation(async () => svc.user);
  svc.user = "me";
  db.tables = {
    company_members: Object.values(sampleNames.people).map((p) => ({ id: p.memberId, user_id: p.userId, invited_email: `${p.role}@example.test`, role: p.role, status: "active" })),
    warehouses: Object.values(sampleNames.warehouses).map((w) => ({ id: w.id, code: w.code, name_ar: w.nameAr, name_en: w.nameEn, branch_id: w.branchId, is_active: true })), items: [],
  };
  db.rpc.report_stock_slips = sampleSlips(true);
});

describe("who may download, and with what", () => {
  it("a bad company, no session, not a member, no inventory area: refused before any read", async () => {
    expect((await GET(new NextRequest("https://app.example/api/inventory/slips/export?company=x"))).status).toBe(400);
    svc.user = null;
    expect((await get()).status).toBe(401);
    svc.user = "me"; svc.shell = null;
    expect((await get()).status).toBe(403);
    svc.shell = { ...sampleShell, can: { ...sampleShell.can, inventory: false } };
    expect((await get()).status).toBe(403);
    expect(db.asked).toEqual([]);
  });
  it("a filter the page refuses is refused here, never exported as another list", async () => {
    for (const [q, field, code] of [["&source=x", "source", "invalid"], ["&item=NOPE", "item", "noItem"], ["&from=2026-12-02&to=2026-12-01", "to", "toBeforeFrom"], ["&warehouse=aaaaaaaa-0000-4000-8000-0000000000f1", "warehouse", "otherWarehouse"]]) {
      const res = await get(q);
      expect([res.status, (await res.json()).detail.errors]).toEqual([400, [{ field, code }]]);
    }
    expect(asked()).toEqual([]);
  });
  it("a refusal of the database is passed on", async () => {
    db.rpc.report_stock_slips = new Error("NOT_A_MEMBER");
    expect((await get()).status).toBe(403);
  });
});

describe("the file", () => {
  it("its rows are the list's, in order, with the list's filters and branch and from the newest", async () => {
    const B = sampleShell.branches[0].id;
    const res = await get(`&source=pos&direction=out&number=5&branch=${B}&after=eyJhdCI6IngifQ`);
    expect(res.headers.get("content-disposition")).toMatch(/^attachment; filename="stock-slips-\d{4}-\d{2}-\d{2}\.csv"$/);
    expect(res.headers.get("cache-control")).toBe("private, no-store");
    expect(asked()).toEqual([{ branch_ids: [B], source: "pos", direction: "out", number: "5", limit: 200 }]);
    const l = await lines(res);
    expect(l[0]).toBe("\uFEFFالتاريخ,النوع,المصدر,رقم المستند,المخزن,عدد الأصناف,القيمة,سجّله");
    const page = [...(await route(ListPage, { companyId: C })).html.matchAll(/<tr[^>]*data-testid="slip-[^>]*>(.*?)<\/tr>/g)].map((m) => text(m[1]).replaceAll("\u2011", "-").replaceAll(",", ""));
    expect(l.slice(1, -1)).toHaveLength(page.length);
    l.slice(1, -1).forEach((row, i) => {
      const [day, kind, source, number, warehouse, , value] = row.split(",").map((x) => x.replace(/^="|"$/g, ""));
      for (const cell of [day.split("-").reverse().join("/"), kind, source.split(" (")[0], number.replace(/^(\d{4})-(\d\d)-(\d\d)$/, "$3/$2/$1"), warehouse, value]) expect(page[i]).toContain(cell);
    });
    expect(l[1]).toContain("نقطة البيع (4 عمليات),وردية MAIN1 · 24/12/2026 08:02");
    expect(l.join("\n")).toMatch(/فاتورة مبيعات \(ملغى\),INV-MAIN-000149/);
  });
  it("without inventory.cost.view: no value column and no figure, whatever the shell says", async () => {
    db.rpc.report_stock_slips = sampleSlips(false);
    const l = await lines(await get());
    expect(l[0]).toBe("\uFEFFالتاريخ,النوع,المصدر,رقم المستند,المخزن,عدد الأصناف,سجّله");
    expect(l.join("\n")).not.toMatch(/القيمة|611900|2650000/);
    // an answer that carried values without saying the caller may see them gives none either
    db.rpc.report_stock_slips = { ...(sampleSlips(true) as object), cost_visible: false } as Json;
    expect((await lines(await get())).join("\n")).not.toMatch(/القيمة|611900/);
  });
  it("in English", async () => {
    at.locale = "en";
    const l = await lines(await get());
    expect(l[0]).toBe("\uFEFFDate,Type,Source,Document number,Warehouse,Items,Value,Recorded by");
    expect(l[2]).toBe("2026-12-24,In,Sales invoice (Reversal),INV-MAIN-000149,Main store,1,26500,owner@example.test");
  });
  it("the till's file is read 200 shifts at a time, and a full one stays within the 30 reads a minute", async () => {
    const one = (sampleSlips(true) as { rows: Json[] }).rows[0];
    db.rpc.report_stock_slips = () => ({ ...(sampleSlips(true) as object), rows: Array.from({ length: 200 }, () => one), truncated: true, next: { at: "t", key: "k" } });
    const l = await lines(await get("&source=pos"));
    expect(l).toHaveLength(1 + SLIPS_EXPORT_CAP + 1 + 1);
    expect(new Set(asked().map((f) => f.limit))).toEqual(new Set([200]));
    expect(asked().length).toBeLessThanOrEqual(30);
    reset();
    db.rpc.report_stock_slips = sampleSlips(true);
    await get("&source=opening");
    expect(asked().map((f) => f.limit)).toEqual([500]);
  });
  it("a filter written twice: the first value, as the page reads it", async () => {
    const sp = { source: ["purchase_invoice", "pos"], direction: ["", "out"], number: ["7", "8"] };
    await get(Object.entries(sp).flatMap(([k, v]) => v.map((x) => `&${k}=${x}`)).join(""));
    expect(asked()).toEqual([{ source: "purchase_invoice", number: "7", limit: 500 }]);
    db.asked.length = 0;
    await route(ListPage, { companyId: C }, sp as unknown as Record<string, string>);
    expect(asked()).toEqual([{ source: "purchase_invoice", number: "7", limit: 50 }]);
  });
  it("a document without a number is named by its day as the date column writes one", async () => {
    const l = await lines(await get());
    expect(l.find((x) => x.includes("مخزون افتتاحي"))).toMatch(/^2026-01-01,[^,]*,[^,]*,2026-01-01,/);
  });
  it("follows the pages, and says so in the last line when it is cut", async () => {
    const one = (sampleSlips(true) as { rows: Json[] }).rows[0];
    let n = 0;
    db.rpc.report_stock_slips = () => ({ ...(sampleSlips(true) as object), rows: Array.from({ length: 500 }, () => one), truncated: ++n < 3, next: { at: `t${n}`, key: "k" } });
    let l = await lines(await get());
    expect(asked().map((f) => f.after)).toEqual([undefined, { at: "t1", key: "k" }, { at: "t2", key: "k" }]);
    expect(l).toHaveLength(1 + 1500 + 1);
    db.rpc.report_stock_slips = () => ({ ...(sampleSlips(true) as object), rows: Array.from({ length: 500 }, () => one), truncated: true, next: { at: "t", key: "k" }, number_cut: true });
    l = await lines(await get("&number=5"));
    expect(l).toHaveLength(1 + SLIPS_EXPORT_CAP + 2 + 1);
    expect(l.at(-3)).toContain("قُطع هذا الملف عند");
    expect(l.at(-2)).toContain("فتظهر الأحدث فقط");
  });
});
