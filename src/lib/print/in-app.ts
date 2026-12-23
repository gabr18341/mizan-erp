// The documents printed inside the app from their own signed-in page (/[companyId]/print/<paper>/<id>), with the company's logo. The share
// link (/share/<token>, no logo) is for the customer, supplier or employee it is sent to: a print never makes one.

export const IN_APP_PAPERS = ["sales_invoice", "sales_quote", "sales_return", "customer_receipt", "purchase_order", "payslip"] as const;
export type InAppPaper = (typeof IN_APP_PAPERS)[number];

export const isInAppPaper = (v: string): v is InAppPaper => (IN_APP_PAPERS as readonly string[]).includes(v);

/** The page that prints one document; `both` = in Arabic and English. A payslip's id is its line in the payroll run. */
export const printHref = (companyId: string, paper: InAppPaper, id: string, both = false): string =>
  `/${companyId}/print/${paper}/${id}${both ? "?lang=both" : ""}`;

/** A payslip's print page, with the run it was opened from: the paper names no id, so the way back travels in the address. */
export const payslipPrintHref = (companyId: string, lineId: string, runId: string): string => `${printHref(companyId, "payslip", lineId)}?run=${runId}`;
