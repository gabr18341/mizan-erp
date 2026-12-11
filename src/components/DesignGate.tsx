import { connection } from "next/server";
import { notFound } from "next/navigation";
import type { ReactNode } from "react";
import { designPreviewEnabled } from "@/lib/design-preview";

/** Design previews use sample data, so they exist only when MIZAN_DESIGN_PREVIEW=1 (the E2E server sets it), and never on a production deployment. */
export async function DesignGate({ children }: { children: ReactNode }) {
  await connection(); // read the env at request time, never baked into a build
  if (!designPreviewEnabled(process.env)) notFound();
  return children;
}
