import { beforeEach, describe, expect, it, vi } from "vitest";
import { NextRequest } from "next/server";

// T010: Supabase Auth answers «busy» (429) to the renewal of a session. The real clients of @supabase/ssr, over a fetch that answers so: auth-js throws the session away
// then, and the device must keep it all the same.
const jar = vi.hoisted(() => ({ cookies: new Map<string, string>(), asked: new Headers() }));
vi.mock("next/headers", () => ({
  cookies: async () => ({
    getAll: () => [...jar.cookies].map(([name, value]) => ({ name, value })),
    set: (name: string, value: string) => { if (value) jar.cookies.set(name, value); else jar.cookies.delete(name); },
    delete: (name: string) => { jar.cookies.delete(name); },
  }),
  headers: async () => jar.asked,
}));
vi.mock("next/server", async (original) => ({ ...(await original<typeof import("next/server")>()), connection: async () => {} }));

process.env.NEXT_PUBLIC_SUPABASE_URL = "https://abc.supabase.co";
process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY = "k";
import { stringToBase64URL } from "@supabase/ssr";
import { GET } from "@/app/auth/closed/route";
import { proxy } from "@/proxy";

const NAME = "sb-abc-auth-token";
const part = (v: object) => stringToBase64URL(JSON.stringify(v));
const token = `${part({ alg: "HS256", typ: "JWT" })}.${part({ sub: "u", exp: 1_000 })}.${stringToBase64URL("s")}`;
const session = `base64-${part({ access_token: token, refresh_token: "r", token_type: "bearer", expires_in: 3600, expires_at: 1_000, user: { id: "u" } })}`;
const auth = vi.fn();
const answer = (status: number, code: string) => auth.mockImplementation(async () => Response.json({ code, message: code }, { status, headers: { "x-supabase-api-version": "2024-01-01" } }));
const closed = () => new NextRequest("https://app.test/auth/closed?next=%2Fc1%2Fsales", { headers: { cookie: `${NAME}=${session}` } });

describe("the renewal of a session answered «busy» (T010)", () => {
  beforeEach(() => {
    jar.cookies = new Map([[NAME, session]]);
    vi.stubGlobal("fetch", auth);
    auth.mockReset();
  });
  it("/auth/closed clears nothing and sends him on, and the proxy before it takes no cookie away; a renewal that is refused clears as before", async () => {
    const page = (body: string) => () => auth.mockImplementation(async () => new Response(body, { status: 429, headers: { "content-type": "text/html" } }));
    // Supabase Auth's own answer, and that of something in front of it, which is no JSON
    for (const busy of [() => answer(429, "over_request_rate_limit"), page("<html>Too many requests</html>"), page("")]) {
      busy();
      expect((await proxy(closed())).headers.getSetCookie()).toEqual([]);
      expect((await GET(closed())).headers.get("location")).toBe("https://app.test/c1/sales");
      expect(jar.cookies.get(NAME)).toBe(session);
    }
    expect(auth).toHaveBeenCalled();

    answer(400, "refresh_token_not_found");
    expect((await proxy(closed())).headers.getSetCookie().join()).toContain("mz_closed=1");
    expect((await GET(closed())).headers.get("location")).toBe("https://app.test/login?closed=1&next=%2Fc1%2Fsales");
    expect(jar.cookies.has(NAME)).toBe(false);
  });
});
