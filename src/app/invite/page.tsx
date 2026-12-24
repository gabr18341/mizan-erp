import type { Metadata } from "next";
import { getTranslations } from "next-intl/server";
import { AuthFrame } from "@/components/AuthFrame";
import { Card } from "@/components/ui/Card";
import { InviteJoin } from "@/features/platform/components/invite/InviteJoin";

export async function generateMetadata(): Promise<Metadata> {
  const t = await getTranslations("invite");
  return { title: t("meta") };
}

/**
 * The invitation, from its link to inside the company (T010). The server draws the frame and knows nothing of the invitation: the token stands after «#»,
 * which a browser does not send. The page's own code reads it there. Links of the earlier shape, /invite/<token>, are moved here by src/proxy.ts.
 */
export default function InvitePage() {
  return (
    <AuthFrame>
      <Card>
        <InviteJoin />
      </Card>
    </AuthFrame>
  );
}
