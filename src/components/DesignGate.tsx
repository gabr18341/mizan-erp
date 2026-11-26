import { connection } from "next/server";
import { notFound } from "next/navigation";
import type { ReactNode } from "react";

/** Design previews use sample data, so they exist only when MIZAN_DESIGN_PREVIEW=1 (the E2E server sets it). */
export async function DesignGate({ children }: { children: ReactNode }) {
  await connection(); // read the env at request time, never baked into a build
  if (process.env.MIZAN_DESIGN_PREVIEW !== "1") notFound();
  return children;
}
