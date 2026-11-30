import { redirect } from "next/navigation";
import { Suspense } from "react";
import { platformService } from "@/features/platform/service";

// "/" only routes: signed out -> login, no company -> onboarding, otherwise the first company.
export default function Home() {
  return (
    <Suspense fallback={null}>
      <Router />
    </Suspense>
  );
}

async function Router(): Promise<never> {
  return redirect(await platformService.homePath());
}
