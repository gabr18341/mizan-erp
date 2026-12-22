import { z } from "zod";

/** `Earlier` (recorded.ts) as an action receives it: at most a day old, a page is not kept longer. */
export const earlierSchema = z.object({ names: z.array(z.string().trim().min(1).max(400)).min(1).max(20), agoMs: z.number().min(0).max(86_400_000) }).optional();
