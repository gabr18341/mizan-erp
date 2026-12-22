"use client";

import type { ReactNode } from "react";
import { Button } from "@/components/ui/Button";
import { useKeepBranch } from "@/lib/hooks/useKeepBranch";

/** A link that keeps the shell's branch, for a component drawn on the server too (it cannot call the hook itself: the report warnings). */
export function KeepBranchLink({ href, children }: { href: string; children: ReactNode }) {
  const keepBranch = useKeepBranch();
  return <Button href={keepBranch(href)}>{children}</Button>;
}
