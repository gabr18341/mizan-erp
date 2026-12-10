"use client";

import { lazyRetry } from "@/components/ui/lazy-retry";

/**
 * The draft editors of the document pages as parts of their own (the voucher, transfer and write-off editors) (nav round N4a round 1, bundle
 * budget): a document's page needs one only for a draft its member may edit, so a posted, sent or cancelled document never downloads it.
 * Built with lazyRetry (nav N4a re-review N2): the page passes the draft's lines read-only as `fallback`, shown while the editor's code loads
 * (also in the server HTML, so nothing can be typed before the editor is there) and, after a failed download, under «تعذّر تحميل هذا الجزء»
 * with «أعد المحاولة» in place; never the root error page. The download starts as soon as the view mounts.
 */
export const VoucherEditorLazy = lazyRetry(() => import("./VoucherEditor").then((m) => m.VoucherEditor));
export const TransferEditorLazy = lazyRetry(() => import("./TransferEditor").then((m) => m.TransferEditor));
export const WriteOffEditorLazy = lazyRetry(() => import("./WriteOffEditor").then((m) => m.WriteOffEditor));
