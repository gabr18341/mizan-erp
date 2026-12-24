"use client";

import { useEffect, useState } from "react";
import { cooldownRemaining, markResendSent, readResendSentAt, RESEND_COOLDOWN_SECONDS } from "@/lib/auth/cooldown";

/**
 * Seconds left before the confirmation email may be resent, ticking once a second. The last send time lives in
 * sessionStorage (written at sign-up and by `start`), so a reload does not bypass the wait.
 */
export function useResendCooldown(email: string) {
  const [remaining, setRemaining] = useState(0);

  useEffect(() => {
    const tick = () => setRemaining(cooldownRemaining(readResendSentAt(email), Date.now()));
    tick();
    const id = window.setInterval(tick, 1000);
    return () => window.clearInterval(id);
  }, [email]);

  return {
    remaining,
    /** `seconds`: what is left of the wait, when the server said so (T010); by default all of it. */
    start: (seconds: number = RESEND_COOLDOWN_SECONDS) => {
      const sentAt = Date.now() - (RESEND_COOLDOWN_SECONDS - seconds) * 1000;
      markResendSent(email, sentAt);
      setRemaining(cooldownRemaining(sentAt, Date.now()));
    },
  };
}
