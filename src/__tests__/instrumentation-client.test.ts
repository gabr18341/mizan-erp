import { describe, expect, it, vi } from "vitest";

// final fix wave (e2e/csp.spec.ts on /login): the client instrumentation puts zod in jitless mode before any schema is built, so zod
// never probes `new Function` (a CSP violation without 'unsafe-eval').
describe("instrumentation-client", () => {
  it("zod builds and parses an object schema without calling Function", async () => {
    await import("../instrumentation-client");
    const spy = vi.spyOn(globalThis, "Function");
    const { z } = await import("zod");
    expect(z.config().jitless).toBe(true);
    const schema = z.object({ email: z.string(), n: z.number() });
    expect(schema.parse({ email: "a@b.c", n: 1 })).toEqual({ email: "a@b.c", n: 1 });
    expect(spy).not.toHaveBeenCalled();
    spy.mockRestore();
  });
});
