import { NextRequest } from "next/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const svc = vi.hoisted(() => ({ currentUserId: vi.fn<() => Promise<string | null>>(), counts: vi.fn() }));
vi.mock("@/features/alerts/service", () => ({ alertsService: svc }));

import { GET } from "../route";

const C = "11111111-1111-4111-8111-111111111111";
const B = "22222222-2222-4222-8222-222222222222";
const call = (q: string) => GET(new NextRequest(`http://localhost/api/alerts/counts?${q}`));
const notStored = (res: Response) => expect(res.headers.get("Cache-Control")).toBe("private, no-store");
beforeEach(() => { vi.resetAllMocks(); svc.currentUserId.mockResolvedValue("u1"); });

describe("GET /api/alerts/counts", () => {
  it("a missing or malformed company or branch id: 400 before the session or the counts", async () => {
    for (const q of ["", "company=x", `company=${C}&branch=x`, `company=${C}&branch=`]) {
      const res = await call(q);
      expect(res.status, q).toBe(400);
      expect(await res.json()).toEqual({ ok: false, code: "VALIDATION_FAILED" });
      notStored(res);
    }
    expect(svc.currentUserId).not.toHaveBeenCalled();
    expect(svc.counts).not.toHaveBeenCalled();
  });
  it("no session: 401, nothing is counted", async () => {
    svc.currentUserId.mockResolvedValue(null);
    const res = await call(`company=${C}`);
    expect(res.status).toBe(401);
    expect(await res.json()).toEqual({ ok: false, code: "NOT_AUTHENTICATED" });
    expect(svc.counts).not.toHaveBeenCalled();
    notStored(res);
  });
  it("a refused RPC: its code with a refusal's status, no counts, not stored", async () => {
    svc.counts.mockResolvedValue({ ok: false, code: "INSUFFICIENT_PERMISSION" });
    const res = await call(`company=${C}`);
    expect(res.status).toBe(403);
    const body = await res.json();
    expect(body).toMatchObject({ ok: false, code: "INSUFFICIENT_PERMISSION" });
    expect(body).not.toHaveProperty("data");
    notStored(res);
  });
  it("the counts, for the company or narrowed to a branch, private and not stored", async () => {
    const answer = { ok: true, data: { overdue: 1 }, warnings: [] };
    svc.counts.mockResolvedValue(answer);
    const res = await call(`company=${C}`);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual(answer);
    notStored(res);
    expect(svc.counts).toHaveBeenLastCalledWith(C, null);
    await call(`company=${C}&branch=${B}`);
    expect(svc.counts).toHaveBeenLastCalledWith(C, B);
  });
});
