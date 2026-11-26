import "server-only";
import { createServerClient as createSsrClient } from "@supabase/ssr";
import { cookies } from "next/headers";
import { connection } from "next/server";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/types/database";

/**
 * Supabase client bound to the signed-in user's session cookies (publishable key only; never service role).
 * Async because `cookies()` is async in Next 16. Reads cookies, so with cacheComponents it must run
 * at request time: inside a Server Action, a Route Handler, or a component behind <Suspense>.
 */
export async function createServerClient(): Promise<SupabaseClient<Database>> {
  // Everything that follows (session refresh in auth-js uses Date.now, queries are per-user) must run at
  // request time. Doing it here, once, covers every repository read instead of each page; cookies() alone
  // is not enough for the prerender pass of routes that read the session without a Suspense above them.
  await connection();
  const cookieStore = await cookies();
  return createSsrClient<Database>(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!,
    {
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
