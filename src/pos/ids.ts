// Device-made identifiers: UUIDv7 for documents (time ordered, so the outbox sorts by creation) and the 32-byte
// base64url share token (TRD 04 §9; the server accepts ^[A-Za-z0-9_-]{43}$).

function bytes(n: number): Uint8Array {
  const b = new Uint8Array(n);
  globalThis.crypto.getRandomValues(b);
  return b;
}

/** RFC 9562 UUIDv7: 48-bit Unix milliseconds, version 7, variant 10, the rest random. */
export function uuidv7(nowMs: number = Date.now()): string {
  const b = bytes(16);
  let ms = Math.floor(nowMs);
  for (let i = 5; i >= 0; i--) {
    b[i] = ms % 256;
    ms = Math.floor(ms / 256);
  }
  b[6] = (b[6] & 0x0f) | 0x70;
  b[8] = (b[8] & 0x3f) | 0x80;
  const h = Array.from(b, (x) => x.toString(16).padStart(2, "0")).join("");
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`;
}

export function shareToken(): string {
  const b = bytes(32);
  let bin = "";
  b.forEach((x) => (bin += String.fromCharCode(x)));
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** `${terminal code}-${counter, 6 digits}` (TRD 04 §4). */
export function invoiceNumber(terminalCode: string, counter: number): string {
  return `${terminalCode}-${String(counter).padStart(6, "0")}`;
}
