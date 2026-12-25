import { NextRequest } from "next/server";
import { beforeEach, describe, expect, it, vi } from "vitest";

const s = vi.hoisted(() => ({ here: "over", forget: vi.fn() }));
vi.mock("@/features/platform/service", () => ({ platformService: { sessionHere: async () => s.here, forgetSession: s.forget } }));
import { GET } from "../route";

const go = async (next: string) => (await GET(new NextRequest(`https://app.test/auth/closed?next=${encodeURIComponent(next)}`))).headers.get("location");

describe("/auth/closed (T010)", () => {
  beforeEach(() => s.forget.mockClear());
  it("a session that is over is cleared, and the sign-in page says so", async () => {
    s.here = "over";
    expect(await go("/c1/sales")).toBe("https://app.test/login?closed=1&next=%2Fc1%2Fsales");
    expect(s.forget).toHaveBeenCalledTimes(1);
  });
  it("one that lives, and one nobody can say anything of, are left alone; the way on stays in this site", async () => {
    for (const here of ["live", "unknown"]) {
      s.here = here;
      expect(await go("/c1/sales")).toBe("https://app.test/c1/sales");
      expect(await go("//evil.example")).toBe("https://app.test/");
    }
    expect(s.forget).not.toHaveBeenCalled();
  });
});
