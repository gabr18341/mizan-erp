import { z } from "zod";

const text = z.string().trim().min(1).max(400);
/** `Earlier` (recorded.ts) as an action receives it. */
export const earlierSchema = z.object({
  names: z.array(text).min(1).max(20), agoMs: z.number().min(0).max(1e12), name: z.string().trim().max(400).optional(), same: z.boolean().optional(), known: z.array(text).max(2000).optional(),
}).optional();
