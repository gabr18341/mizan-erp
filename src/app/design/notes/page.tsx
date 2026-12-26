import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { sampleRate } from "../accounting-sample";
import { sampleShell } from "../sample";
import { NotesGallery } from "./NotesGallery";

/** The notification centre on sample data (T014-2; e2e/notifications.spec.ts). */
export default function NotesPreview() {
  return <Suspense fallback={null}><DesignGate><AppShell logos={shellLogos} data={sampleShell} rate={sampleRate}><NotesGallery /></AppShell></DesignGate></Suspense>;
}
