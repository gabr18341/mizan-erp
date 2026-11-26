import { AuthFrame } from "@/components/AuthFrame";
import { OnboardingWizard } from "@/features/platform/components/OnboardingWizard";

// Signed-out visitors are redirected to /login by the proxy; the RPC authorizes the creation itself.
export default function OnboardingPage() {
  return (
    <AuthFrame>
      <OnboardingWizard />
    </AuthFrame>
  );
}
