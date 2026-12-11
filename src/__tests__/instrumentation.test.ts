import { describe, expect, it } from "vitest";
import { errorLogLine } from "../instrumentation";

const CO = "0b9d6a8e-1c2f-4a3b-9d4e-5f6a7b8c9d0e";
describe("onRequestError log line", () => {
  it("is one JSON line with route, digest and companyId, and no message, query or headers", () => {
    const err = Object.assign(new Error("customer Ahmed owes 500"), { digest: "d123" });
    const line = errorLogLine(err, { path: `/${CO}/sales?q=ahmed` }, { routePath: "/[companyId]/sales", routeType: "render" });
    expect(line).not.toContain("\n");
    expect(line).not.toMatch(/Ahmed|ahmed|owes/);
    expect(JSON.parse(line)).toEqual({
      level: "error", event: "request_error", route: "/[companyId]/sales", routeType: "render", digest: "d123", companyId: CO,
    });
  });
  it("omits companyId and digest when absent", () => {
    const o = JSON.parse(errorLogLine("x", { path: "/login" }, { routePath: "/login", routeType: "route" }));
    expect(o.companyId).toBeUndefined();
    expect(o.digest).toBeUndefined();
  });
  it("never throws on a missing request, and never logs the string undefined for a digest", () => {
    const o = JSON.parse(
      errorLogLine({ digest: undefined }, undefined, { routePath: "/x", routeType: "render" }),
    );
    expect(o.digest).toBeUndefined();
    expect(o.companyId).toBeUndefined();
  });
  it("does not take a document id past the first segment for the company", () => {
    const o = JSON.parse(errorLogLine("x", { path: `/pos/${CO}` }, { routePath: "/pos/[terminalId]", routeType: "render" }));
    expect(o.companyId).toBeUndefined();
  });
});
