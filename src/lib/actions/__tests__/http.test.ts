import { describe, expect, it } from "vitest";
import { actionResponse } from "../http";
import { fail, ok } from "../result";

describe("actionResponse", () => {
  it("maps the result to a private JSON response with its status", async () => {
    const good = actionResponse(ok({ a: 1 }));
    expect(good.status).toBe(200);
    expect(good.headers.get("Cache-Control")).toBe("private, no-store");
    expect(await good.json()).toEqual({ ok: true, data: { a: 1 }, warnings: [] });
    expect([
      fail("NOT_AUTHENTICATED"), fail("TERMINAL_NOT_ACTIVE"), fail("INSUFFICIENT_PERMISSION"), fail("RATE_LIMITED"), fail("VALIDATION_FAILED"),
      fail("MFA_REQUIRED"),
    ].map((r) => actionResponse(r).status)).toEqual([401, 403, 403, 429, 400, 403]);
  });
});
