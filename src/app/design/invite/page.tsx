import type { Metadata } from "next";
import { Suspense } from "react";
import { AuthFrame } from "@/components/AuthFrame";
import { AuthLoader } from "@/components/Loaders";
import { DesignGate } from "@/components/DesignGate";
import { Card } from "@/components/ui/Card";
import { InvitePreviewScreen } from "./InvitePreviewScreen";

export const metadata: Metadata = { title: "design: invite" };

/** Every screen of the invitation page (T010) with sample data: `?screen=signup|code|…` (InvitePreviewScreen lists them). */
export default function InviteDesign({ searchParams }: PageProps<"/design/invite">) {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AuthFrame>
          <Card>
            <Suspense fallback={<AuthLoader />}>
              <Screen searchParams={searchParams} />
            </Suspense>
          </Card>
        </AuthFrame>
      </DesignGate>
    </Suspense>
  );
}

async function Screen({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const { screen } = await searchParams;
  return <InvitePreviewScreen screen={typeof screen === "string" ? screen : "signup"} />;
}
