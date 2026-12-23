import { Suspense } from "react";
import { AppShell } from "@/components/AppShell";
import { shellLogos } from "@/components/ShellLogos";
import { DesignGate } from "@/components/DesignGate";
import { letterheadFrom } from "@/components/print-letterhead";
import { Link } from "@/components/ui/Link";
import { PaperFrame, Row, Stack } from "@/components/ui/layout";
import { OrderView } from "@/features/purchases/components/OrderView";
import { SharedDocumentView } from "@/features/sales/components/SharedDocumentView";
import { sampleBareCompany, sampleBranch, sampleCompany, sampleLogo, sampleLogos, sampleOrder, sampleShared, variantOf } from "../print-sample";
import { sampleShell } from "../sample";
import { inventoryDocs } from "./inventory-docs";
import { officeDocs } from "./office-docs";
import { reportDocs } from "./report-docs";

/**
 * Unified printing, every printed document on sample data (design preview mode). `?doc=` picks the document: the share-link documents
 * (invoice, quote, return, receipt, po-share, payslip) as the public page shows them, `?app=1` the same ones as /[companyId]/print prints them inside
 * the app, with the logo, and the in-app documents inside the shell (their
 * PrintDocument is on paper only: print preview or `emulateMedia print` shows it). `?logo=0` prints without a logo, `?bare=1` a company with
 * its name only, `?lang=both` the share page in Arabic and English. `?logo=tall|wide|broken`, `?lines=60`, `?status=draft|cancelled` and
 * `?long=1` show what a real company sends to the printer.
 */
export default function PrintPreview({ searchParams }: PageProps<"/design/print">) {
  return (
    <Suspense fallback={null}>
      <DesignGate>
        <Body searchParams={searchParams} />
      </DesignGate>
    </Suspense>
  );
}

const IN_APP = ["po", ...Object.keys(inventoryDocs), ...Object.keys(officeDocs), ...Object.keys(reportDocs)];

async function Body({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const sp = await searchParams;
  const doc = typeof sp.doc === "string" ? sp.doc : "invoice";
  const company = sp.bare === "1" ? sampleBareCompany : sampleCompany;
  const logo = sp.logo === "0" ? null : sampleLogos[String(sp.logo)] ?? sampleLogo;
  const variant = <T extends object>(d: T) => variantOf(d, { lines: Number(sp.lines) || undefined, status: typeof sp.status === "string" ? sp.status : undefined, long: sp.long === "1" });
  const shared = sampleShared[doc];
  if (shared) {
    const own = variant(sp.bare === "1" ? { ...shared, company: { name: sampleBareCompany.name } } as typeof shared : shared);
    if (sp.app === "1") {
      return <AppShell logos={shellLogos} data={sampleShell}><Stack gap="lg"><Index /><SharedDocumentView doc={own} both={sp.lang === "both"} logo={logo} /></Stack></AppShell>;
    }
    return (
      <PaperFrame>
        <Stack gap="lg">
          <Index />
          <SharedDocumentView doc={own} both={sp.lang === "both"} />
        </Stack>
      </PaperFrame>
    );
  }
  // as the pages do: the purchase papers name their issuing branch, the others say it in their own rows
  const letterhead = await letterheadFrom(company, logo, { branch: /^(po|purchase|supplier)/.test(doc) ? sampleBranch : null });
  return (
    <AppShell logos={shellLogos} data={sampleShell}>
      <Stack gap="lg">
        <Index />
        {doc === "po" ? <OrderView companyId={sampleShell.company.id} branch={null} order={variant(sampleOrder)} saved={false} phoneHref={null} can={{ write: false, invoice: false }} letterhead={letterhead} /> : null}
        {inventoryDocs[doc]?.(letterhead, variant) ?? officeDocs[doc]?.(letterhead, variant) ?? reportDocs[doc]?.(letterhead, variant) ?? null}
      </Stack>
    </AppShell>
  );
}

function Index() {
  return (
    <Row noPrint>
      {[...Object.keys(sampleShared), ...IN_APP].map((k) => <Link key={k} href={`/design/print?doc=${k}`}>{k}</Link>)}
    </Row>
  );
}
