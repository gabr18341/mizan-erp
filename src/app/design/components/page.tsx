import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { DesignGate } from "@/components/DesignGate";
import { sampleRate } from "../accounting-sample";
import { sampleShell } from "../sample";
import { Gallery } from "./Gallery";

/** The shared components with sample data (src/components/ui/README.md). */
export default function ComponentsPreview() {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AppShell data={sampleShell} rate={sampleRate}>
          <Gallery />
        </AppShell>
      </DesignGate>
    </Suspense>
  );
}
