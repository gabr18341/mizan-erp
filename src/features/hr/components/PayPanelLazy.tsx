"use client";

import { lazyRetry } from "@/components/ui/lazy-retry";

/**
 * The pay panel of an employee's card, fetched with the page only for a payroll viewer (fix round 1): everyone else never downloads it,
 * and a failed fetch on a weak line shows «أعد المحاولة» in its place instead of taking the card down.
 */
export const PayPanelLazy = lazyRetry(() => import("./PayPanel").then((m) => m.PayPanel));
