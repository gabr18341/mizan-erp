import { createTranslator } from "next-intl";
import { getTranslations } from "next-intl/server";
import arMessages from "@/i18n/ar.json";
import enMessages from "@/i18n/en.json";
import { Stack } from "@/components/ui/layout";
import { Text } from "@/components/ui/text";
import { hasIdentityLines } from "./shared-company";
import type { SharedCompanyLines } from "./shared-company";

/**
 * The seller's identity under the page header of a shared document (Mizan missing fields M3): the English name on a two-language page, the
 * tax number and the commercial registration (labelled), and the company's address, phone and email. Renders nothing when none is set, so a
 * page of a company without them is exactly as before. Server-rendered, printed with the page.
 */
export async function SharedCompanyIdentity({ lines, both = false }: { lines: SharedCompanyLines; both?: boolean }) {
  if (!hasIdentityLines(lines)) return null;
  const tHere = await getTranslations("share");
  const tAr = createTranslator({ locale: "ar", messages: arMessages, namespace: "share" });
  const tEn = createTranslator({ locale: "en", messages: enMessages, namespace: "share" });
  const label = (k: "taxNumber" | "commercialRegistration") => (both ? `${tAr(k)} · ${tEn(k)}` : tHere(k));
  return (
    <Stack>
      {lines.nameEn ? <Text variant="meta"><bdi dir="ltr">{lines.nameEn}</bdi></Text> : null}
      {lines.taxNumber ? <Text variant="meta" testId="shared-tax-number">{label("taxNumber")}: <bdi dir="ltr">{lines.taxNumber}</bdi></Text> : null}
      {lines.commercialRegistration ? <Text variant="meta">{label("commercialRegistration")}: <bdi dir="ltr">{lines.commercialRegistration}</bdi></Text> : null}
      {lines.contact ? <Text variant="meta"><bdi>{lines.contact}</bdi></Text> : null}
    </Stack>
  );
}
