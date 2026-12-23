import { z } from "zod";

/** `CashConfirm` (negative-cash.ts) as an action receives it: the accounts he was shown below zero and said yes to. */
export const cashConfirmSchema = z.array(z.object({ cashAccountId: z.uuid(), balanceAfter: z.number().optional() })).max(1000).optional();
