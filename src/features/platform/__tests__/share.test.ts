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

  // supabase-js turns a fetch that threw into { message: "<name>: <message>", details: "...Caused by: <cause>...<stack>", code: "" } with
  // status 0. Production logged only { code: '', status: 0 }, which cannot say why; the name, message and cause are logged now, never
  // the stack and never the token.
  it("logs an unknown failure with its name, message and cause next to code and status, without the token or a stack", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    anon.rpc.mockResolvedValue({ data: null, status: 0, error: {
      code: "", hint: "", message: "TypeError: fetch failed for secret-token",
      details: "TypeError: fetch failed\n\nCaused by: Error: connect ECONNREFUSED 10.0.0.1:443 (ECONNREFUSED)\n    at TCPConnectWrap.afterConnect (node:net:1555:16)",
    } });
    expect(await platformRepo.publicDocumentView("secret-token")).toMatchObject({ ok: false, code: "UNKNOWN" });
    expect(log).toHaveBeenCalledTimes(1);
    expect(log.mock.calls[0]).toEqual(["rpc failed", {
      code: "", status: 0, message: "TypeError: fetch failed for [token]", cause: "Error: connect ECONNREFUSED 10.0.0.1:443 (ECONNREFUSED)",
    }]);
    expect(JSON.stringify(log.mock.calls)).not.toContain("secret-token");
    expect(JSON.stringify(log.mock.calls)).not.toContain("afterConnect");
  });

  it("logs no cause when supabase-js gives none (a stack only, or a PostgREST error)", async () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    anon.rpc.mockResolvedValue({ data: null, status: 0, error: { code: "", hint: "", message: "AbortError: This operation was aborted", details: "AbortError: This operation was aborted\n    at x (y.js:1:1)" } });
    await platformRepo.publicDocumentView("tok");
    anon.rpc.mockResolvedValue({ data: null, status: 404, error: { code: "PGRST202", hint: null, message: "Could not find the function", details: null } });
    await platformRepo.publicDocumentView("tok");
    expect(log.mock.calls).toEqual([
      ["rpc failed", { code: "", status: 0, message: "AbortError: This operation was aborted" }],
      ["rpc failed", { code: "PGRST202", status: 404, message: "Could not find the function" }],
    ]);
  });
});
