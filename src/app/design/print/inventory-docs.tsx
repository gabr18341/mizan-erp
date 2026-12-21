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

/**
 * Unified printing preview (/design/print?doc=<key>): the inventory documents on sample data, each rendered by its real view inside the shell
 * with the sample letterhead. Their PrintDocument is on paper only (print preview / emulateMedia print).
 */
const voucher = (direction: "issue" | "receipt", letterhead: Letterhead) => (
  <VoucherDocView ctx={ownerCtx} doc={sampleVoucher(direction, "posted", true)} names={sampleNames} warehouses={[]}
    reasons={sampleReasons.filter((r) => r.direction === direction)} averages={null} letterhead={letterhead} />
);

export const inventoryDocs: Record<string, (letterhead: Letterhead) => ReactNode> = {
  "issue-voucher": (letterhead) => voucher("issue", letterhead),
  "receipt-voucher": (letterhead) => voucher("receipt", letterhead),
  transfer: (letterhead) => (
    <TransferDocView ctx={ownerCtx} doc={sampleTransferReceived} names={sampleNames} warehouses={[]} destinations={[]} approvers={[]} letterhead={letterhead} />
  ),
  count: (letterhead) => (
    <CountDocView ctx={ownerCtx} doc={sampleCountPosted} names={sampleNames} categories={sampleCategories} letterhead={letterhead} />
  ),
  "write-off": (letterhead) => (
    <WriteOffDocView ctx={ownerCtx} doc={sampleWriteOffPosted} names={sampleNames} warehouses={[]} approvers={sampleApprovers} letterhead={letterhead} />
  ),
  opening: (letterhead) => <OpeningDocView ctx={ownerCtx} doc={sampleOpening} names={sampleNames} letterhead={letterhead} />,
};
