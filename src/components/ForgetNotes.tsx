"use client";

import { useEffect } from "react";
import { forgetNotes } from "@/lib/hooks/useNotify";

/** On the pages of someone who is not signed in (yet, or any more: a session that ended sends him here): nothing said to a member is kept in the tab. */
export function ForgetNotes() {
  useEffect(() => forgetNotes(), []);
  return null;
}
