"use client";

import { useLinkStatus } from "next/link";
import type { ReactNode } from "react";
import { Spinner } from "./Spinner";

/**
 * Inside a next/link: while the click's navigation is on its way, shows a spinner (in place of `idle`, when given), so a tap on a
 * slow page is answered at once. Must be rendered inside the <Link>.
 */
export function LinkPending({ idle }: { idle?: ReactNode }) {
  const { pending } = useLinkStatus();
  if (pending) return <Spinner size="sm" />;
  return idle ?? null;
}
