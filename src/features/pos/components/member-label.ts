"use client";

import { useTranslations } from "next-intl";
import { useCallback } from "react";
import type { LocalUser } from "@/pos/types";

/** A member's name on the device; a member without a profile name or an invite email (often the owner) shows the role's name. */
export function useMemberLabel(): (u: Pick<LocalUser, "name" | "role"> | undefined) => string {
  const roles = useTranslations("roles");
  // stable while the language is the same: the POS client is built once per cashier from callbacks that use it
  return useCallback((u) => {
    if (!u) return "";
    if (u.name && u.name.trim()) return u.name;
    return roles.has(u.role) ? roles(u.role) : u.role;
  }, [roles]);
}
