import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { sampleRate } from "../../../accounting-sample";
import { sampleShell } from "../../../sample";
import { Cases } from "../Cases";

/** The cases of the notification centre on two pages (T014-2 fix round 1; e2e/notifications.spec.ts). */
export default function CasesPreview() {
  return <Suspense fallback={null}><DesignGate><AppShell logos={shellLogos} data={sampleShell} rate={sampleRate}><Cases next="/design/notes/cases" /></AppShell></DesignGate></Suspense>;
}
