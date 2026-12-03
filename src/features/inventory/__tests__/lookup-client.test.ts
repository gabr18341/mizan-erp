import { afterEach, describe, expect, it, vi } from "vitest";
import { LOOKUP_TIMEOUT_MS, fetchLookup } from "../components/lookup-client";

// m3-8: a lookup that never answers must end (the label re-pricing then reverts and says so), not keep the screen busy for ever.
describe("fetchLookup has a timeout", () => {
  afterEach(() => { vi.useRealTimers(); vi.unstubAllGlobals(); });
  const hanging = () => vi.fn((_url: string, init?: RequestInit) => new Promise<Response>((_res, rej) => {
    init?.signal?.addEventListener("abort", () => rej(new DOMException("aborted", "AbortError")));
  }));
  it("rejects after LOOKUP_TIMEOUT_MS", async () => {
    vi.useFakeTimers();
    vi.stubGlobal("fetch", hanging());
    const p = fetchLookup("c", "SUG1");
    const seen = p.catch((e: unknown) => e);
    await vi.advanceTimersByTimeAsync(LOOKUP_TIMEOUT_MS);
    expect(await seen).toBeInstanceOf(Error);
    expect(LOOKUP_TIMEOUT_MS).toBeLessThanOrEqual(30_000);
  });
  it("the caller's own cancel still works", async () => {
    vi.stubGlobal("fetch", hanging());
    const ctl = new AbortController();
    const p = fetchLookup("c", "SUG1", { signal: ctl.signal });
    ctl.abort();
    await expect(p).rejects.toThrow();
  });
  it("an answer in time is returned", async () => {
    vi.stubGlobal("fetch", vi.fn(async () => new Response(JSON.stringify({ ok: true, data: { items: [], warnings: [] }, warnings: [] }))));
    await expect(fetchLookup("c", "SUG1")).resolves.toMatchObject({ ok: true });
  });
});
