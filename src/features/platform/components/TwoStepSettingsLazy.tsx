"use client";

import { lazyRetry } from "@/components/ui/lazy-retry";

/**
 * «التحقق بخطوتين» in the member's settings, fetched after the page is ready: its Supabase Auth client is ~60 KB, which would put this
 * merchant page over the 200 KB budget (T005 Task 13b). A failed fetch shows the retry box, never a broken page.
 */
export const TwoStepSettingsLazy = lazyRetry(() => import("./TwoStep").then((m) => m.TwoStepSettings));
