// Handing the till over to another cashier (owner decision O41, nav N4b): selling under cashier rotation is forbidden, so another cashier
// = the current one closes their shift, the queue is fully uploaded, they sign out, the next one signs in with their own account. The
// order is fixed and each step needs the one before it; the whole of it needs a connection (the upload and the sign-out).

export type HandOverStep =
  /** no connection: hand-over waits; the current cashier may keep selling */
  | "offline"
  /**
   * the server refused this device's shift open or close and it holds the queue (round 1, I2): the shift may still be open on the server and
   * the next cashier's documents would wait behind it, so there is no sign-out until a supervisor resolves it (the review board, or an online
   * close from the shifts page)
   */
  | "held"
  /** the cashier's shift is still open: close it (count the drawer) first */
  | "close_shift"
  /** documents of this device are not uploaded yet: upload them first (the count is shown, with a retry) */
  | "upload"
  /** nothing is left: sign out */
  | "sign_out";

export function handOverStep(s: { online: boolean; shiftOpen: boolean; unsent: number; held?: boolean }): HandOverStep {
  if (!s.online) return "offline";
  if (s.held) return "held";
  if (s.shiftOpen) return "close_shift";
  if (s.unsent > 0) return "upload";
  return "sign_out";
}

/** The till's key (session storage, per tab) of the cashier who opened the till with their POS PIN. */
export const cashierKey = (terminalId: string) => `mizan-pos-cashier:${terminalId}`;
