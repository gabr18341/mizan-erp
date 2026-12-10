"use client";

import { createContext } from "react";
import type { ShellPermissions } from "@/types/platform";

/**
 * The company and the member's shell flags, for the fix actions of the pages inside the app shell (AppShell provides it; FixAction
 * reads it). Its own module so the shell does not load the fix actions themselves (bundle budget).
 */
export const FixScope = createContext<{ companyId: string; can: Partial<ShellPermissions> } | null>(null);
