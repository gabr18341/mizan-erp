import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// The share page must read through the SESSION-LESS client: a signed-in visitor's session never widens what a link shows, and
// public_document_view is executable by anon only.
const session = vi.hoisted(() => ({ rpc: vi.fn() }));
const anon = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({ createServerClient: async () => ({ rpc: session.rpc }) }));
vi.mock("@/lib/supabase/anon", () => ({ createAnonClient: () => ({ rpc: anon.rpc }) }));

import { platformRepo } from "../repository";

beforeEach(() => vi.resetAllMocks());
afterEach(() => vi.restoreAllMocks());

describe("platformRepo.publicDocumentView", () => {
  it("calls public_document_view with the token on the anon client, never the session client", async () => {
    anon.rpc.mockResolvedValue({ data: { type: "sales_invoice" }, error: null, status: 200 });
    const res = await platformRepo.publicDocumentView("tok");
    expect(res).toEqual({ ok: true, data: { type: "sales_invoice" }, warnings: [] });
    expect(anon.rpc).toHaveBeenCalledWith("public_document_view", { p_token: "tok" });
    expect(session.rpc).not.toHaveBeenCalled();
  });

  it("returns NOT_FOUND and RATE_LIMITED as codes, without logging the token", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    anon.rpc.mockResolvedValue({ data: null, error: { code: "P0001", message: "NOT_FOUND" }, status: 400 });
    expect(await platformRepo.publicDocumentView("secret-token")).toMatchObject({ ok: false, code: "NOT_FOUND" });
    anon.rpc.mockResolvedValue({ data: null, error: { code: "PT429", message: "RATE_LIMITED", details: '{"retry_after":12}' }, status: 429 });
    expect(await platformRepo.publicDocumentView("secret-token")).toMatchObject({ ok: false, code: "RATE_LIMITED" });
    expect(JSON.stringify(log.mock.calls)).not.toContain("secret-token");
  });
});
