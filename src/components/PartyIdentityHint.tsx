import { Fragment } from "react";
import { useTranslations } from "next-intl";
import { hasPartyIdentity } from "@/types/party";

/**
 * M7 (migration 20270121000007): the party's tax number and commercial registration under his name on a document page, as the document
 * shows them (its snapshot first: the repositories' partyShown). Nothing when neither is set. The numbers keep their own direction (bdi ltr).
 */
export function PartyIdentityHint({ identity }: { identity?: { taxNumber: string | null; commercialRegistration: string | null } | null }) {
  const t = useTranslations("party");
  if (!identity || !hasPartyIdentity(identity)) return null;
  const parts = ([["taxNumber", identity.taxNumber], ["commercialRegistration", identity.commercialRegistration]] as const)
    .filter((p): p is readonly ["taxNumber" | "commercialRegistration", string] => typeof p[1] === "string" && p[1].trim() !== "");
  return (
    <>
      {parts.map(([k, v], i) => (
        <Fragment key={k}>{i > 0 ? " · " : null}{t(k)}: <bdi dir="ltr">{v}</bdi></Fragment>
      ))}
    </>
  );
}
