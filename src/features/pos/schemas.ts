import { z } from "zod";

// The envelope only (TRD 04 §5, the device protocol in src/pos/protocol.ts): ONE ordered list of documents, each
// {kind, seq, payload}, seq strictly increasing (the device outbox order), at most 50. The documents themselves are checked field by
// field by pos_sync, which answers per document (a bad document is rejected and kept as a sync issue, never lost).
export const POS_BATCH_MAX = 50; // = SYNC_MAX_DOCS of src/pos/protocol.ts (pos_sync batch/too_large); a test keeps them equal

const doc = z.strictObject({
  kind: z.enum(["shift", "cash_movement", "invoice", "shift_close"]),
  seq: z.number().int().min(0).max(Number.MAX_SAFE_INTEGER),
  payload: z.record(z.string(), z.unknown()),
});

export const posBatchSchema = z
  .strictObject({ docs: z.array(doc).max(POS_BATCH_MAX) })
  .refine((b) => b.docs.every((d, i) => i === 0 || d.seq > b.docs[i - 1].seq), { message: "not_ordered" });
// The byte cap (SYNC_MAX_BYTES of src/pos/protocol.ts) is checked by the action (actions.ts): schemas may not import the device code.

// uploaderUserId (O41, nav N4b round 1 C1): the account the device means to upload as, REQUIRED for any document (only the empty probe may
// omit it); the action refuses the request under another session
export const syncPosBatchSchema = z.object({ companyId: z.uuid(), terminalId: z.uuid(), batch: posBatchSchema, uploaderUserId: z.uuid().optional() })
  .refine((i) => i.batch.docs.length === 0 || i.uploaderUserId !== undefined, { path: ["uploaderUserId"], message: "required" });

/**
 * The member's own offline POS PIN (pos_pin_set): pin = 4-6 digits, or null to clear it; currentPin = the PIN in force, needed to change
 * or clear an existing one (a first set ignores it).
 */
export const setPosPinSchema = z.object({
  companyId: z.uuid(),
  pin: z.string().regex(/^[0-9]{4,6}$/).nullable(),
  currentPin: z.string().regex(/^[0-9]{4,6}$/).nullable().optional(),
});

/** pos_pin_set's answer: a wrong or missing current PIN is an answer, not an error (locked_until after the 5th in a row). */
export type PosPinResult = { ok: true; has_pos_pin: boolean } | { ok: false; code: "INVALID_PIN"; locked_until?: string };

export const posTerminalQuerySchema = z.object({ company: z.uuid(), terminal: z.uuid() });
export const posDeltaQuerySchema = posTerminalQuerySchema.extend({ since: z.iso.datetime({ offset: true }) });
