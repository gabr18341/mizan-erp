import { Suspense } from "react";
import { AuthFrame } from "@/components/AuthFrame";
import { DesignGate } from "@/components/DesignGate";
import { OnboardingWizard } from "@/features/platform/components/OnboardingWizard";

// Preview of the wizard without a session (screenshots). Submitting it would fail: it has no user.
export default function OnboardingPreview() {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AuthFrame>
          <OnboardingWizard />
        </AuthFrame>
      </DesignGate>
    </Suspense>
  );
}
