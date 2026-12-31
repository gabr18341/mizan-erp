import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { sessionAsk } from "../session-ask";

// PX-1 round 1: the answer to a question asked with the dead session takes that session's cookie away, by its name. Once the person may be signing in, in another tab, it must
// not arrive any more: it would take the new session.
describe("the dialog's question about the session (PX-1)", () => {
  const asked: { signal: AbortSignal; answer: (ok: boolean) => void }[] = [];
  const net = vi.fn((_url: RequestInfo | URL, init?: RequestInit) => new Promise<Response>((done, no) => {
    const signal = init!.signal!;
    signal.addEventListener("abort", () => no(new DOMException("aborted", "AbortError")));
    asked.push({ signal, answer: (ok) => done(new Response("{}", { status: ok ? 200 : 401 })) });
  }));
  beforeEach(() => { vi.useFakeTimers(); asked.length = 0; });
  afterEach(() => { vi.useRealTimers(); });

  it("dropped (he pressed «sign in», left the page or closed the dialog): the request is cut, and its answer is «no»", async () => {
    const session = sessionAsk(net);
    const answer = session.ask();
    session.drop();
    expect(asked[0].signal.aborted).toBe(true);
    expect(await answer).toBe(false);
    session.drop(); // nothing on its way: nothing happens
  });
  it("the question at the opening waits three seconds and no more; one asked when he comes back waits for a slow line", async () => {
    const session = sessionAsk(net);
    const first = session.ask(3_000);
    await vi.advanceTimersByTimeAsync(2_999);
    expect(asked[0].signal.aborted).toBe(false);
    await vi.advanceTimersByTimeAsync(1);
    expect(asked[0].signal.aborted).toBe(true);
    expect(await first).toBe(false);
    const later = session.ask();
    await vi.advanceTimersByTimeAsync(30_000);
    expect(asked[1].signal.aborted).toBe(false);
    asked[1].answer(true);
    expect(await later).toBe(true);
  });
  it("a new question cuts the one before it; an answered one is not cut later", async () => {
    const session = sessionAsk(net);
    const one = session.ask();
    const two = session.ask(3_000);
    expect([asked[0].signal.aborted, asked[1].signal.aborted]).toEqual([true, false]);
    expect(await one).toBe(false);
    asked[1].answer(false);
    expect(await two).toBe(false);
    await vi.advanceTimersByTimeAsync(10_000);
    expect(asked[1].signal.aborted).toBe(false);
  });
});
