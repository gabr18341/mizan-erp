import type { ReactNode } from "react";
import type { Letterhead } from "@/components/print-letterhead";
import { CountDocView } from "@/features/inventory/components/stock/views-counts";
import { OpeningDocView } from "@/features/inventory/components/stock/views-opening-doc";
import { TransferDocView } from "@/features/inventory/components/stock/views-transfer-doc";
import { VoucherDocView } from "@/features/inventory/components/stock/views-voucher-doc";
import { WriteOffDocView } from "@/features/inventory/components/stock/views-writeoff-doc";
import { sampleCategories } from "../inventory-sample";
import {
  ownerCtx, sampleApprovers, sampleCountPosted, sampleNames, sampleOpening, sampleTransferReceived, sampleWriteOffPosted,
} from "../stock-sample";
import { sampleReasons, sampleVoucher } from "../voucher-sample";
import type { Variant } from "./office-docs";

/**
 * Unified printing preview (/design/print?doc=<key>): the inventory documents on sample data, each rendered by its real view inside the shell
 * with the sample letterhead. Their PrintDocument is on paper only (print preview / emulateMedia print).
 */
const voucher = (direction: "issue" | "receipt", letterhead: Letterhead, variant: Variant) => (
  <VoucherDocView ctx={ownerCtx} doc={variant(sampleVoucher(direction, "posted", true))} names={sampleNames} warehouses={[]}
    reasons={sampleReasons.filter((r) => r.direction === direction)} averages={null} letterhead={letterhead} />
);

export const inventoryDocs: Record<string, (letterhead: Letterhead, variant: Variant) => ReactNode> = {
  "issue-voucher": (letterhead, variant) => voucher("issue", letterhead, variant),
  "receipt-voucher": (letterhead, variant) => voucher("receipt", letterhead, variant),
  transfer: (letterhead, variant) => (
    <TransferDocView ctx={ownerCtx} doc={variant(sampleTransferReceived)} names={sampleNames} warehouses={[]} destinations={[]} approvers={[]} letterhead={letterhead} />
  ),
  count: (letterhead, variant) => (
    <CountDocView ctx={ownerCtx} doc={variant(sampleCountPosted)} names={sampleNames} categories={sampleCategories} letterhead={letterhead} />
  ),
  "write-off": (letterhead, variant) => (
    <WriteOffDocView ctx={ownerCtx} doc={variant(sampleWriteOffPosted)} names={sampleNames} warehouses={[]} approvers={sampleApprovers} letterhead={letterhead} />
  ),
  opening: (letterhead, variant) => <OpeningDocView ctx={ownerCtx} doc={variant(sampleOpening)} names={sampleNames} letterhead={letterhead} />,
};
