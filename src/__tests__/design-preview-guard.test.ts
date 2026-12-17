import { describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";

vi.mock("@supabase/ssr", () => ({
  createServerClient: () => ({ auth: { getClaims: async () => ({ data: null, error: null }) } }),
}));
import {
  designPreviewBuildWarning,
  designPreviewBlocked,
  designPreviewEnabled,
} from "../lib/design-preview";
import { proxy } from "../proxy";

describe("design preview guard", () => {
  it("is enabled only with MIZAN_DESIGN_PREVIEW=1 outside production", () => {
    expect(designPreviewEnabled({ MIZAN_DESIGN_PREVIEW: "1" })).toBe(true);
    expect(designPreviewEnabled({ MIZAN_DESIGN_PREVIEW: "1", VERCEL_ENV: "preview" })).toBe(true);
    expect(designPreviewEnabled({})).toBe(false);
    expect(designPreviewEnabled({ MIZAN_DESIGN_PREVIEW: "0" })).toBe(false);
  });
  it("is off on production even when the variable is 1", () => {
    const env = { MIZAN_DESIGN_PREVIEW: "1", VERCEL_ENV: "production" };
    expect(designPreviewBlocked(env)).toBe(true);
    expect(designPreviewEnabled(env)).toBe(false);
  });
  it("warns in the build log only when set on production", () => {
    expect(designPreviewBuildWarning({ MIZAN_DESIGN_PREVIEW: "1", VERCEL_ENV: "production" })).toMatch(/MIZAN_DESIGN_PREVIEW/);
    expect(designPreviewBuildWarning({ MIZAN_DESIGN_PREVIEW: "1", VERCEL_ENV: "preview" })).toBeNull();
    expect(designPreviewBuildWarning({ VERCEL_ENV: "production" })).toBeNull();
    expect(designPreviewBuildWarning({})).toBeNull();
  });
  it("proxy answers 404 for /design on a production deployment with the variable set", async () => {
    vi.stubEnv("MIZAN_DESIGN_PREVIEW", "1");
    vi.stubEnv("VERCEL_ENV", "production");
    const res = await proxy(new NextRequest("http://localhost/design/inventory/items"));
    expect(res.status).toBe(404);
    vi.unstubAllEnvs();
  });
  it("proxy lets /design through when the guard has not tripped", async () => {
    vi.stubEnv("MIZAN_DESIGN_PREVIEW", "1");
    vi.stubEnv("VERCEL_ENV", "preview");
    const res = await proxy(new NextRequest("http://localhost/design"));
    expect(res.status).toBe(200);
    vi.unstubAllEnvs();
  });
});
