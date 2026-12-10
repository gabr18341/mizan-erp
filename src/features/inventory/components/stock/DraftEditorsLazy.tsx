"use client";

import dynamic from "next/dynamic";

/**
 * The draft editors of the document pages as parts of their own (the voucher, transfer and write-off editors) (nav round N4a round 1, bundle budget): a document's page needs one only for a draft its member may
 * edit, so a posted, sent or cancelled document never downloads it. It is still rendered on the server (the draft's fields are in the HTML) and
 * its code is fetched with the page when the draft is shown.
 */
export const VoucherEditorLazy = dynamic(() => import("./VoucherEditor").then((m) => m.VoucherEditor));
export const TransferEditorLazy = dynamic(() => import("./TransferEditor").then((m) => m.TransferEditor));
export const WriteOffEditorLazy = dynamic(() => import("./WriteOffEditor").then((m) => m.WriteOffEditor));
