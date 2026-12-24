import "server-only";
import { createServerClient as createSsrClient } from "@supabase/ssr";
import { cookies, headers } from "next/headers";
import { connection } from "next/server";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/types/database";
import { CLOSED_COOKIE, closedAnswer, PATH_HEADER, saysClosed, whereFrom } from "@/lib/actions/closed-session";

/**
 * Supabase client bound to the signed-in user's session cookies (publishable key only; never service role).
 * Async because `cookies()` is async in Next 16. Reads cookies, so with cacheComponents it must run
 * at request time: inside a Server Action, a Route Handler, or a component behind <Suspense>.
 *
 * T010: when the API answers that this session was closed elsewhere, the answer is made one that every repository reads alike (closed-session.ts), and an action or a
 * route handler leaves a mark in a cookie: Next then draws the page again, whose reads lead out, and the proxy sees it on the next page. `mark: false` for the
 * till, which must stay where it is with what it holds and says so itself.
 */
export async function createServerClient({ mark = true }: { mark?: boolean } = {}): Promise<SupabaseClient<Database>> {
  // Everything that follows (session refresh in auth-js uses Date.now, queries are per-user) must run at
  // request time. Doing it here, once, covers every repository read instead of each page; cookies() alone
  // is not enough for the prerender pass of routes that read the session without a Suspense above them.
  await connection();
  const [cookieStore, asked] = await Promise.all([cookies(), headers()]);
  return createSsrClient<Database>(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!,
    {
      global: {
        fetch: async (input: RequestInfo | URL, init?: RequestInit) => {
          const res = await fetch(input, init);
          if (res.status !== 401 || !String(input instanceof Request ? input.url : input).includes("/rest/v1/") || !(await saysClosed(res))) return res;
          let where = whereFrom(asked);
          if (mark && where !== "page") {
            try {
              cookieStore.set(CLOSED_COOKIE, "1", { httpOnly: true, sameSite: "lax", path: "/", maxAge: 600 });
            } catch {
              // cookies cannot be written while a page is drawn: this is the page that Next draws again after the action, and a page leaves
              if (where === "action") where = "page";
            }
          }
          return closedAnswer(where, asked.get(PATH_HEADER) ?? "/");
        },
      },
      cookies: {
        getAll: () => cookieStore.getAll(),
        setAll: (toSet) => {
          try {
            toSet.forEach(({ name, value, options }) =>
              cookieStore.set(name, value, options),
            );
          } catch {
            // Called from a Server Component (cookies are read-only there); proxy.ts refreshes the session.
          }
        },
      },
    },
  );
}
