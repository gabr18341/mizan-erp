import { getTranslations } from "next-intl/server";
import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { Stack } from "@/components/ui/layout";
import { PageHeader } from "@/components/ui/text";
import { AuditLog, auditTypes } from "@/features/audit/components/AuditLog";
import { sampleShell } from "../../sample";
import { sampleAuditNames, sampleAuditPeople, sampleOperations } from "./sample-operations";

async function Audit() {
  const [t, ts] = await Promise.all([getTranslations("settings.audit"), getTranslations("settings")]);
  return (
    <Stack gap="lg">
      <PageHeader eyebrow={ts("eyebrow")} title={t("title")} intro={t("intro")} />
      <AuditLog base="/design/settings/audit" keep={{}} operations={sampleOperations} names={sampleAuditNames} types={auditTypes(sampleShell.can)} people={sampleAuditPeople}
        hrefOf={(path) => `/design/settings/audit?open=${path}`} form={{ table: "", number: "", user: "", from: "", to: "" }} invalid={[]} firstHref={null} nextHref="/design/settings/audit?older=1" />
    </Stack>
  );
}

/** «سجل التدقيق» as operations, with one line of each family and two that the reader may not open. */
export default function AuditPreview() {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <AppShell logos={shellLogos} data={sampleShell}><Audit /></AppShell>
      </DesignGate>
    </Suspense>
  );
}
