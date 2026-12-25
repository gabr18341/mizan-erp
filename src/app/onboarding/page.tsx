import { Suspense } from "react";
import { AuthFrame } from "@/components/AuthFrame";
import { AuthLoader } from "@/components/Loaders";
import { OnboardingWizard } from "@/features/platform/components/OnboardingWizard";
import { OwnInvitations } from "@/features/platform/components/invite/OwnInvitations";
import { platformService } from "@/features/platform/service";

// Signed-out visitors are redirected to /login by the proxy; the RPC authorizes the creation itself.
export default function OnboardingPage() {
  return (
    <AuthFrame>
      <Suspense fallback={<AuthLoader />}>
        <Start />
      </Suspense>
    </AuthFrame>
  );
}

/**
 * T010: a person whose own e-mail has an open invitation is offered it before he is asked to make a company. When it cannot be read, the page says so and tries again
 * instead of leaving him with «create a company» alone.
 */
async function Start() {
  const own = await platformService.myInvitations();
  return <OwnInvitations own={own.ok ? own.data : null} otherwise={<OnboardingWizard />} />;
}
