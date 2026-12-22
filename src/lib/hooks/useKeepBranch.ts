"use client";

import { useSearchParams } from "next/navigation";
import { carryBranch } from "@/lib/branch/current-branch";

/** For the links a client component shows: the same href with the shell's branch of this page (R42). */
export function useKeepBranch(): (href: string) => string {
  const search = String(useSearchParams() ?? "");
  return (href) => carryBranch(href, search);
}
