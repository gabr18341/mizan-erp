import { NextRequest } from "next/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const svc = vi.hoisted(() => ({ currentUserId: vi.fn<() => Promise<string | null>>() }));
const stock = vi.hoisted(() => ({ receiptUnder: vi.fn() }));
vi.mock("@/features/inventory/service", () => ({ inventoryService: svc, stockService: stock }));

import { GET } from "../route";

const [C, I, R] = [1, 2, 3].map((n) => `${n}1111111-1111-4111-8111-111111111111`);
const call = (q = `company=${C}&invoice=${I}&request=${R}`) => GET(new NextRequest(`http://localhost/api/inventory/receipts/request?${q}`));
beforeEach(() => { vi.resetAllMocks(); svc.currentUserId.mockResolvedValue("u1"); });

describe("GET /api/inventory/receipts/request: what became of a request (P2-20)", () => {
  it("says the note, or that there is none; private, never stored", async () => {
    stock.receiptUnder.mockResolvedValue({ ok: true, data: { recorded: null }, warnings: [] });
    const res = await call();
    expect([res.status, res.headers.get("Cache-Control"), await res.json()]).toEqual([200, "private, no-store", { ok: true, data: { recorded: null }, warnings: [] }]);
    expect(stock.receiptUnder).toHaveBeenCalledWith(C, I, R);
  });
  it("nobody signed in, ids that are none, a refusal, a failed read: never «there is none»", async () => {
    svc.currentUserId.mockResolvedValue(null);
    expect((await call()).status).toBe(401);
    expect((await call(`company=${C}&invoice=${I}&request=x`)).status).toBe(400);
    expect(stock.receiptUnder).not.toHaveBeenCalled();
    svc.currentUserId.mockResolvedValue("u1");
    stock.receiptUnder.mockResolvedValue({ ok: false, code: "INSUFFICIENT_PERMISSION" });
    expect((await call()).status).toBe(403);
    stock.receiptUnder.mockRejectedValue(new Error("boom"));
    const failed = await call();
    expect([failed.status, await failed.json()]).toEqual([500, { ok: false, code: "UNKNOWN" }]);
  });
});
