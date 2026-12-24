import type { ActionResult } from "./result";

/**
 * A write sent by fetch to a route handler, for a file on a line that may hang. A server action is not enough there: the browser sends server actions one after
 * another, so one that never answers holds back every later one of the page (its own «try again» too), and it cannot be taken back. This one is
 * really ended after `ms`, and what comes after it leaves at once.
 * Throws when no answer came (the network, the time, a page that is not the route's): what it did stands, so only for a write that may be sent again.
 */
export async function postForm<T>(url: string, body: FormData | Record<string, string>, ms: number): Promise<ActionResult<T>> {
  const stop = new AbortController();
  const timer = setTimeout(() => stop.abort(new Error("TIMEOUT")), ms);
  try {
    const res = await fetch(url, { method: "POST", signal: stop.signal, headers: { Accept: "application/json", ...(body instanceof FormData ? {} : { "Content-Type": "application/json" }) },
      body: body instanceof FormData ? body : JSON.stringify(body) });
    const answer = (await res.json()) as ActionResult<T>;
    if (typeof answer?.ok !== "boolean") throw new Error("NO_ANSWER");
    return answer;
  } finally {
    clearTimeout(timer);
  }
}
