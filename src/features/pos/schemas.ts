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

export const syncPosBatchSchema = z.object({ companyId: z.uuid(), terminalId: z.uuid(), batch: posBatchSchema });

/** The member's own offline POS PIN: 4-6 digits, or null to clear it (pos_pin_set). */
export const setPosPinSchema = z.object({ companyId: z.uuid(), pin: z.string().regex(/^[0-9]{4,6}$/).nullable() });

export const posTerminalQuerySchema = z.object({ company: z.uuid(), terminal: z.uuid() });
export const posDeltaQuerySchema = posTerminalQuerySchema.extend({ since: z.iso.datetime({ offset: true }) });
