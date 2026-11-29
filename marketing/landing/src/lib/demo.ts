import type { StringKey } from "@/i18n/strings";

/** Illustration figures shown in the scenes; not real prices. */
export const START_RATE = 2500;
export const END_RATE = 2700;

export const RATE_ITEMS: { k: StringKey; usd: number }[] = [
  { k: "it1", usd: 2.4 },
  { k: "it2", usd: 6.8 },
  { k: "it3", usd: 1.15 },
];

export const TICKETS: { n: string; a: string; p: StringKey }[] = [
  { n: "MAIN1-000231", a: "12,500", p: "cash" },
  { n: "MAIN1-000232", a: "8,000", p: "bankak" },
  { n: "MAIN1-000233", a: "31,250", p: "cash" },
  { n: "MAIN1-000234", a: "4,500", p: "credit" },
  { n: "MAIN1-000235", a: "19,750", p: "cash" },
];

/** Shift total before the offline sales, and the running additions as tickets queue up. */
export const SHIFT_BASE = 412500;
export const SHIFT_STEPS = [0, 12500, 20500, 51750, 56250, 76000];

export const fmt = (n: number) => Math.round(n).toLocaleString("en-US");
export const round50 = (n: number) => Math.round(n / 50) * 50;
