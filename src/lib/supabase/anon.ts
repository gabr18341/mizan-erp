import { createClient } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { connection } from "next/server";
import type { Database } from "@/types/database";

/**
 * Session-less client for public links only (e.g. /share/[token]). Publishable key only.
 * Async for the same reason as createServerClient: its queries must run at request time. With cacheComponents and partialPrefetching,
 * Next also runs a runtime prerender of the page beside each request; a fetch started there hangs and rejects when that prerender ends,
 * which supabase-js reports as a failed RPC (status 0). connection() keeps every query of this client out of every prerender.
 */
export async function createAnonClient(): Promise<SupabaseClient<Database>> {
  await connection();
  return createClient<Database>(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!,
    { auth: { persistSession: false, autoRefreshToken: false } },
  );
}
