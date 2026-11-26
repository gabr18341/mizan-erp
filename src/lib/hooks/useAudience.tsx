"use client";

import { createContext, useContext } from "react";
import type { ReactNode } from "react";

export type Audience = "merchant" | "accountant";

const AudienceContext = createContext<Audience>("merchant");

/** Accountant UI (PRD 00 section 3) for accountant roles; merchant UI for everyone else. */
export function audienceFor(role: string): Audience {
  return role === "accountant" || role === "external_accountant" ? "accountant" : "merchant";
}

export function AudienceProvider({ role, children }: { role: string; children: ReactNode }) {
  return <AudienceContext value={audienceFor(role)}>{children}</AudienceContext>;
}

/** Which vocabulary the UI speaks: merchant ("اعتمد البيع") or accountant ("ترحيل الفاتورة"). */
export function useAudience(): Audience {
  return useContext(AudienceContext);
}
