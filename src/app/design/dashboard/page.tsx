import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { DesignGate } from "@/components/DesignGate";
import { DashboardEmpty } from "@/features/platform/components/DashboardEmpty";
import { sampleShell } from "../sample";

export default function DashboardPreview() {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AppShell data={sampleShell}>
          <DashboardEmpty companyName={sampleShell.company.name} />
        </AppShell>
      </DesignGate>
    </Suspense>
  );
}
