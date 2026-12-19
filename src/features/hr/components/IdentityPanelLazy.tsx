"use client";

import { lazyRetry } from "@/components/ui/lazy-retry";

/**
 * The identity panel of an employee's card (M4), fetched with the page only for hr.employees.manage: everyone else never downloads it, and
 * a failed fetch on a weak line shows «أعد المحاولة» in its place instead of taking the card down (PayPanelLazy's pattern).
 */
export const IdentityPanelLazy = lazyRetry(() => import("./IdentityPanel").then((m) => m.IdentityPanel));
