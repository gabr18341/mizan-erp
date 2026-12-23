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
const none = { post: false, cancel: false, prices: false, items: false, returns: false, pay: false };

/**
 * Unified printing preview (/design/print?doc=<key>): the office documents on sample data, each rendered by its real view inside the shell
 * with the sample letterhead. Their PrintDocument is on paper only (print preview / emulateMedia print).
 */
export const officeDocs: Record<string, (letterhead: Letterhead) => ReactNode> = {
  "purchase-return": (letterhead) => <ReturnView companyId={companyId} branch={null} doc={samplePurchaseReturn} saved={false} letterhead={letterhead} />,
  // these three get their print button from their page, so the preview adds it (the same paper and scope as the page)
  "supplier-payment": (letterhead) => <><Row noPrint><PrintAction label="اطبع" paper="a4" scope="document" /></Row><PaymentPrint payment={sampleSupplierPayment} letterhead={letterhead} /></>,
  "purchase-invoice": (letterhead) => (
    <PurchaseInvoiceView companyId={companyId} branch={null} inv={samplePurchaseInvoice} boxes={sampleBoxes} saved={false} usdRate={null} today="2026-12-21" can={none}
      letterhead={letterhead} />
  ),
  journal: (letterhead) => <><Row noPrint><PrintAction label="اطبع" paper="a4" scope="document" /></Row><JournalView entry={sampleJournal} accounts={sampleAccounts} branches={sampleShell.branches} letterhead={letterhead} /></>,
  payroll: (letterhead) => <><Row noPrint><PrintAction label="اطبع" paper="a4-landscape" scope="document" /></Row><RunPrint run={samplePayrollRun} branchNames={branchNames} letterhead={letterhead} /></>,
};
