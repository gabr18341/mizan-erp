import { describe, expect, it, vi } from "vitest";
import { CLOSED_EVENT, holdUnanswered, tellsClosed, unanswered, watchClosed } from "../closed-watch";

const page = (path = "/c1/purchases/invoices/new") => new URL(path, "https://app.test");
const action = { method: "POST", headers: { "Next-Action": "a1" } };
const refusal = '1:{"ok":false,"code":"NOT_AUTHENTICATED","detail":{"reason":"session_closed","where":"action"}}';

describe("a press refused because the session is over (T010)", () => {
  it("an action: said by the proxy, by its own answer, or by an error's digest; any other answer is not one", async () => {
    expect(await tellsClosed("/c1", action, new Response("", { headers: { "x-mz-closed": "1" } }), page())).toBe(true);
    expect(await tellsClosed("/c1", action, new Response(refusal), page())).toBe(true);
    expect(await tellsClosed("/c1", action, new Response('1:E{"digest":"session_closed"}'), page())).toBe(true);
    expect(await tellsClosed("/c1", action, new Response('1:{"ok":false,"code":"NOT_AUTHENTICATED"}'), page())).toBe(false);
    expect(await tellsClosed("/c1", { method: "POST" }, new Response(refusal), page())).toBe(false);
  });
  it("a route handler: 401 to a post of this site; not a read, not the pictures of a list, not another site", async () => {
    const no = () => new Response("{}", { status: 401 });
    expect(await tellsClosed("/api/attachments", { method: "POST" }, no(), page())).toBe(true);
    expect(await tellsClosed("/api/alerts/counts", undefined, no(), page())).toBe(false);
    expect(await tellsClosed("/api/inventory/item-images", { method: "POST" }, no(), page())).toBe(false);
    expect(await tellsClosed("https://db.test/api/x", { method: "POST" }, no(), page())).toBe(false);
  });
  it("the till and the invitation have their own words", async () => {
    for (const p of ["/pos/t1?company=c1", "/invite"]) expect(await tellsClosed("/x", action, new Response(refusal), page(p))).toBe(false);
  });
  it("the answer reaches the form as it was, and the page hears once", async () => {
    const win = Object.assign(new EventTarget(), { location: { href: page().href }, fetch: vi.fn(async () => new Response(refusal)) }) as unknown as Window & typeof globalThis;
    const heard = vi.fn();
    win.addEventListener(CLOSED_EVENT, heard);
    const stop = watchClosed(win);
    expect(await (await win.fetch("/c1", action)).text()).toBe(refusal);
    await vi.waitFor(() => expect(heard).toHaveBeenCalledTimes(1));
    stop();
    await win.fetch("/c1", action);
    expect(heard).toHaveBeenCalledTimes(1);
  });
  // PX-1 round 1: Supabase Auth answered with something that is no JSON (4xx): the session is dropped without the proxy saying so, and Next draws the page again signed out
  it("refused, and the page drawn again without a session: said, and said as a page whose content may be gone", async () => {
    const drawn = (body: string, headers: Record<string, string> = { "x-action-revalidated": "1" }) => async () => new Response(body, { headers });
    const refused = '1:{"ok":false,"code":"NOT_AUTHENTICATED"}';
    const hear = async (answer: () => Promise<Response>, path?: string) => {
      const win = Object.assign(new EventTarget(), { location: { href: page(path).href }, fetch: answer }) as unknown as Window & typeof globalThis;
      const heard: unknown[] = [];
      win.addEventListener(CLOSED_EVENT, (e) => heard.push((e as CustomEvent).detail));
      watchClosed(win);
      await win.fetch("/c1", action);
      await new Promise((r) => setTimeout(r, 5));
      return heard;
    };
    expect(await hear(drawn(refused))).toEqual([{ lost: true }]);
    expect(await hear(drawn(refusal, {}))).toEqual([{ lost: false }]);
    expect(await hear(drawn("", { "x-mz-closed": "1" }))).toEqual([{ lost: false }]);
    // refused with the page as it was (Auth does not answer): the form says it; saved with the page drawn again, its messages naming the code: nothing to say
    expect(await hear(drawn(refused, {}))).toEqual([]);
    expect(await hear(drawn('1:{"ok":true}\n2:{"errors":{"NOT_AUTHENTICATED":"x"}}'))).toEqual([]);
    expect(await hear(drawn(refused), "/invite")).toEqual([]);
  });
  // PX-10
  it("a route handler's 401 while Supabase Auth is only busy: the session is still in the browser, and nobody says that it is over", async () => {
    const post = { method: "POST" }, busy = new Response("{}", { status: 401 }), judged = new Response("{}", { status: 401, headers: { "cache-control": "private, no-store" } });
    expect(await tellsClosed("/api/attachments", post, busy, page(), "a=1; sb-127-auth-token=base64-x")).toBe(false);
    expect(await tellsClosed("/api/attachments", post, judged, page(), "a=1; sb-127-auth-token=base64-x")).toBe(true);
    expect(await tellsClosed("/api/attachments", post, busy, page(), "a=1")).toBe(true);
  });
  // PX-11: the page drawn again takes the form away before the answer is read; whether an earlier press waited is known when this one goes
  it("a page drawn again after an earlier press without an answer: said with that press, though the form is gone by then", async () => {
    let form = holdUnanswered();
    const win = Object.assign(new EventTarget(), { location: { href: page().href }, fetch: async () => { form(); return new Response('1:{"ok":false,"code":"NOT_AUTHENTICATED"}', { headers: { "x-action-revalidated": "1" } }); } }) as unknown as Window & typeof globalThis;
    const heard: unknown[] = [];
    win.addEventListener(CLOSED_EVENT, (e) => heard.push((e as CustomEvent).detail));
    watchClosed(win);
    await win.fetch("/c1", action);
    await vi.waitFor(() => expect(heard).toEqual([{ lost: true, maybeSaved: true }]));
    form = () => {};
  });
  it("a form whose earlier press has no answer says so for as long as it has none: «nothing was saved» is not said then (T013)", () => {
    expect(unanswered()).toBe(false);
    const one = holdUnanswered(), two = holdUnanswered();
    one(); one();
    expect(unanswered()).toBe(true);
    two();
    expect(unanswered()).toBe(false);
  });
});
