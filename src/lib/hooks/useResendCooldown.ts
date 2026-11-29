"use client";

import { useEffect, useState } from "react";
import { cooldownRemaining, markResendSent, readResendSentAt } from "@/lib/auth/cooldown";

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
    start: () => {
      markResendSent(email);
      setRemaining(cooldownRemaining(Date.now(), Date.now()));
    },
  };
}
