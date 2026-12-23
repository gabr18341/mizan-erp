import { NextRequest } from "next/server";
import { beforeEach, expect, it, vi } from "vitest";

const svc = vi.hoisted(() => ({ currentUserId: vi.fn(), itemThumbs: vi.fn() }));
vi.mock("@/features/inventory/service", () => ({ inventoryService: svc }));
import { POST } from "../route";

const C = "cccccccc-0000-4000-8000-000000000001", OTHER = "dddddddd-0000-4000-8000-000000000001";
const path = (company: string, n = 1) => `${company}/items/aaaaaaaa-0000-4000-8000-000000000001/bbbbbbbb-0000-4000-8000-${String(n).padStart(12, "0")}.webp`;
const post = (b: unknown) => POST(new NextRequest("https://app.example/api/pos/item-thumbs", { method: "POST", body: typeof b === "string" ? b : JSON.stringify(b) }));
beforeEach(() => { vi.resetAllMocks(); svc.currentUserId.mockResolvedValue("u1"); svc.itemThumbs.mockResolvedValue([{ path: path(C), base64: "AAAA" }]); });

it("gives the pictures the member's session may read, and is cached nowhere", async () => {
  const r = await post({ company: C, paths: [path(C)] });
  expect([r.status, r.headers.get("cache-control")]).toEqual([200, "private, no-store"]);
  expect(await r.json()).toMatchObject({ ok: true, data: [{ path: path(C), base64: "AAAA" }] });
});
it("refuses another company's path, an address, more than twenty, none, and what is no JSON, before any read", async () => {
  for (const b of [{ company: C, paths: [path(C), path(OTHER)] }, { company: C, paths: ["https://x.test/a.webp"] }, { company: C, paths: [`${path(C)}/../x`] }, { company: C, paths: Array.from({ length: 21 }, (_, n) => path(C, n)) },
    { company: C, paths: [] }, { company: "x", paths: [path(C)] }, "nope"]) expect((await post(b)).status).toBe(400);
  expect(svc.itemThumbs).not.toHaveBeenCalled();
});
it("refuses a signed-out device", async () => {
  svc.currentUserId.mockResolvedValue(null);
  expect((await post({ company: C, paths: [path(C)] })).status).toBe(401);
  expect(svc.itemThumbs).not.toHaveBeenCalled();
});
it("a picture that could not be read this time is named as failed, beside the ones that could", async () => {
  svc.itemThumbs.mockResolvedValue([{ path: path(C), base64: "AAAA" }, { path: path(C, 2), failed: true }]);
  expect(await (await post({ company: C, paths: [path(C), path(C, 2), path(C, 3)] })).json()).toMatchObject({ ok: true, data: [{ path: path(C), base64: "AAAA" }, { path: path(C, 2), failed: true }] });
});
