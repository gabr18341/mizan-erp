import { createBrowserClient } from "@supabase/ssr";
import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/types/database";

/**
 * Browser-side Supabase client (publishable key only; never service role). Used for the auth calls so Supabase
 * rate-limits per end-user IP instead of per server IP. The session lands in the same cookies the server client
 * reads (src/lib/supabase/server.ts), so Server Components and the proxy see it on the next request.
 * Client-only: call it from event handlers and effects, never during render on the server.
 */
export function getBrowserClient(): SupabaseClient<Database> {
  return createBrowserClient<Database>(
    process.env.NEXT_PUBLIC_SUPABASE_URL!,
    process.env.NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY!,
  );
}
