import { beforeEach, describe, expect, it, vi } from "vitest";

// With cacheComponents + partialPrefetching, Next runs a runtime prerender of /share/[token] next to every request. An uncached fetch
// there hangs and rejects when that prerender ends, and supabase-js reported the rejection as a failed RPC (`rpc failed {code:'',status:0}`
// on every open). The anon client waits for connection() first, so its queries never start inside a prerender.
const calls = vi.hoisted(() => [] as string[]);
vi.mock("next/server", () => ({ connection: vi.fn(async () => { calls.push("connection"); }) }));
vi.mock("@supabase/supabase-js", () => ({
  createClient: vi.fn((url: string, key: string, opts: unknown) => { calls.push("createClient"); return { url, key, opts }; }),
}));

import { createClient } from "@supabase/supabase-js";
import { createAnonClient } from "../anon";

beforeEach(() => { calls.length = 0; });

describe("createAnonClient", () => {
  it("waits for the request (connection) before it makes the client", async () => {
    await createAnonClient();
    expect(calls).toEqual(["connection", "createClient"]);
  });

  it("is session-less: the publishable key, no stored or refreshed session", async () => {
    await createAnonClient();
    expect(vi.mocked(createClient).mock.calls[0][2]).toEqual({ auth: { persistSession: false, autoRefreshToken: false } });
  });
});
