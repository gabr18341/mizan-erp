// The PIN check on the device (TRD 04 §7): the bcrypt hash cached by pos_bootstrap, compared offline. Five wrong PINs lock
// that member for five minutes (the lock is kept in IndexedDB so a reload does not clear it).
import bcrypt from "bcryptjs";
import { getMeta, setMeta } from "./local-repository";
import type { PosDb } from "./local-repository";

const MAX_FAILS = 5;
const LOCK_MS = 5 * 60_000;
type PinState = { fails: number; lockedUntil: number | null };

export function createPinGuard({ db, now = () => Date.now() }: { db: PosDb; now?: () => number }) {
  const key = (memberId: string) => `pin:${memberId}`;
  const state = async (memberId: string): Promise<PinState> => (await getMeta<PinState>(db, key(memberId))) ?? { fails: 0, lockedUntil: null };

  async function lockedUntil(memberId: string): Promise<number | null> {
    const s = await state(memberId);
    return s.lockedUntil !== null && s.lockedUntil > now() ? s.lockedUntil : null;
  }

  return {
    lockedUntil,
    async verify(memberId: string, pin: string): Promise<boolean> {
      if (!/^[0-9]{4,8}$/.test(pin)) return false;
      if (await lockedUntil(memberId)) return false;
      const user = await db.users.get(memberId);
      if (!user?.pin_hash) return false;
      if (await bcrypt.compare(pin, user.pin_hash)) {
        await setMeta(db, key(memberId), { fails: 0, lockedUntil: null });
        return true;
      }
      const s = await state(memberId);
      const expired = s.lockedUntil !== null; // a past lock: start counting again
      const fails = (expired ? 0 : s.fails) + 1;
      await setMeta(db, key(memberId), fails >= MAX_FAILS ? { fails: 0, lockedUntil: now() + LOCK_MS } : { fails, lockedUntil: null });
      return false;
    },
  };
}
