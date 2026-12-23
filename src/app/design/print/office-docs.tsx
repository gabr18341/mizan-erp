import type { ReactNode } from "react";
import type { Letterhead } from "@/components/print-letterhead";
import { PrintAction } from "@/components/ui/PrintAction";
import { Row } from "@/components/ui/layout";
import { JournalView } from "@/features/accounting/components/JournalView";
import { RunPrint } from "@/features/hr/components/RunPrint";
import { PaymentPrint } from "@/features/purchases/components/PaymentPrint";
import { PurchaseInvoiceView } from "@/features/purchases/components/PurchaseInvoiceView";
import { ReturnView } from "@/features/purchases/components/ReturnView";
import { sampleAccounts } from "../accounting-sample";
import { sampleShell } from "../sample";
import { sampleBoxes, sampleJournal, samplePayrollRun, samplePurchaseInvoice, samplePurchaseReturn, sampleSupplierPayment } from "./office-sample";

const companyId = sampleShell.company.id;
const branchNames = Object.fromEntries(sampleShell.branches.map((b) => [b.id, b.nameAr]));
const boxNames = Object.fromEntries(sampleBoxes.map((b) => [b.id, b.name]));
/** the page's ?lines= / ?status= / ?long= applied to a sample (variantOf) */
export type Variant = <T extends object>(doc: T) => T;
const none = { post: false, cancel: false, prices: false, items: false, returns: false, pay: false };

/**
 * Unified printing preview (/design/print?doc=<key>): the office documents on sample data, each rendered by its real view inside the shell
 * with the sample letterhead. Their PrintDocument is on paper only (print preview / emulateMedia print).
 */
export const officeDocs: Record<string, (letterhead: Letterhead, variant: Variant) => ReactNode> = {
  "purchase-return": (letterhead, variant) => <ReturnView companyId={companyId} branch={null} doc={variant(samplePurchaseReturn)} saved={false} letterhead={letterhead} />,
  // these three get their print button from their page, so the preview adds it (the same paper and scope as the page)
  "supplier-payment": (letterhead, variant) => <><Row noPrint><PrintAction label="اطبع" paper="a4" scope="document" /></Row><PaymentPrint payment={variant(sampleSupplierPayment)} letterhead={letterhead} /></>,
  "purchase-invoice": (letterhead, variant) => (
    <PurchaseInvoiceView companyId={companyId} branch={null} inv={{ ...variant(samplePurchaseInvoice), boxNames }} owed={{ state: "known", open: "989350.00" }} saved={false} usdRate={null} today="2026-12-21" can={none}
      letterhead={letterhead} />
  ),
  journal: (letterhead, variant) => <><Row noPrint><PrintAction label="اطبع" paper="a4" scope="document" /></Row><JournalView entry={variant(sampleJournal)} accounts={sampleAccounts} branches={sampleShell.branches} allBranches letterhead={letterhead} /></>,
  payroll: (letterhead, variant) => <><Row noPrint><PrintAction label="اطبع" paper="a4-landscape" scope="document" /></Row><RunPrint run={variant(samplePayrollRun)} branchNames={branchNames} letterhead={letterhead} only={null} /></>,
  // the same run printed by a member of one branch
  "payroll-part": (letterhead, variant) => <><Row noPrint><PrintAction label="اطبع" paper="a4-landscape" scope="document" /></Row><RunPrint run={{ ...variant(samplePayrollRun), lines: samplePayrollRun.lines.slice(0, 1) }} branchNames={branchNames} letterhead={letterhead} only={sampleShell.branches[0].nameAr} /></>,
};
