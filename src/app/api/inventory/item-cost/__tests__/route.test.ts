import { NextRequest } from "next/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const svc = vi.hoisted(() => ({ currentUserId: vi.fn<() => Promise<string | null>>() }));
const stock = vi.hoisted(() => ({ itemAverageCost: vi.fn() }));
vi.mock("@/features/inventory/service", () => ({ inventoryService: svc, stockService: stock }));

import { GET } from "../route";

const C = "11111111-1111-4111-8111-111111111111";
const I = "22222222-2222-4222-8222-222222222222";
const call = (q: string) => GET(new NextRequest(`http://localhost/api/inventory/item-cost?${q}`));
beforeEach(() => { vi.resetAllMocks(); svc.currentUserId.mockResolvedValue("u1"); });

describe("GET /api/inventory/item-cost", () => {
  it("unauthenticated: refused, nothing is read", async () => {
    svc.currentUserId.mockResolvedValue(null);
    const res = await call(`company=${C}&item=${I}`);
    expect(res.status).toBe(401);
    expect(await res.json()).toEqual({ ok: false, code: "NOT_AUTHENTICATED" });
    expect(stock.itemAverageCost).not.toHaveBeenCalled();
  });
  it("malformed ids: refused before the session or the service", async () => {
    const res = await call("company=x&item=y");
    expect(res.status).toBe(400);
    expect(svc.currentUserId).not.toHaveBeenCalled();
    expect(stock.itemAverageCost).not.toHaveBeenCalled();
  });
  it("a member without inventory.cost.view: 403, no figure, and not the answer for «no known cost»", async () => {
    stock.itemAverageCost.mockResolvedValue({ ok: false, code: "INSUFFICIENT_PERMISSION", detail: { code: "cost_restricted" } });
    const res = await call(`company=${C}&item=${I}`);
    const body = await res.json();
    expect(res.status).toBe(403);
    expect(body.ok).toBe(false);
    expect(JSON.stringify(body)).not.toMatch(/avgCostBase/);
    // the answer for an item without a known cost is a 200 with a null average: a different status and shape
    stock.itemAverageCost.mockResolvedValue({ ok: true, data: { avgCostBase: null }, warnings: [] });
    const none = await call(`company=${C}&item=${I}`);
    expect(none.status).toBe(200);
    expect((await none.json()).data).toEqual({ avgCostBase: null });
  });
  it("a cost holder gets the figure", async () => {
    stock.itemAverageCost.mockResolvedValue({ ok: true, data: { avgCostBase: "1850" }, warnings: [] });
    const res = await call(`company=${C}&item=${I}`);
    expect(res.status).toBe(200);
    expect((await res.json()).data).toEqual({ avgCostBase: "1850" });
    expect(stock.itemAverageCost).toHaveBeenCalledWith(C, I);
  });
  it("every answer is private and not stored", async () => {
    stock.itemAverageCost.mockResolvedValue({ ok: true, data: { avgCostBase: "1" }, warnings: [] });
    for (const res of [await call(`company=${C}&item=${I}`), await call("company=x&item=y")]) expect(res.headers.get("Cache-Control")).toBe("private, no-store");
    svc.currentUserId.mockResolvedValue(null);
    expect((await call(`company=${C}&item=${I}`)).headers.get("Cache-Control")).toBe("private, no-store");
    svc.currentUserId.mockResolvedValue("u1");
    stock.itemAverageCost.mockRejectedValue(new Error("boom"));
    const failed = await call(`company=${C}&item=${I}`);
    expect(failed.status).toBe(500);
    expect(failed.headers.get("Cache-Control")).toBe("private, no-store");
    expect(JSON.stringify(await failed.json())).not.toContain("boom");
  });
});
