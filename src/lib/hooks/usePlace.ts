"use client";

import { useTranslations } from "next-intl";
import type { DocumentPlace } from "@/lib/branch/document-default";

const NOWHERE: DocumentPlace = { branchId: null, shell: null, names: {} };

/** The words of a warehouse or box field that starts in the document's branch (DocumentPlace): the options' names and the empty field's lines. */
export function usePlace(place: DocumentPlace = NOWHERE) {
  const t = useTranslations("ui.place");
  const branch = (place.branchId && place.names[place.branchId]) || "";
  const none = (rows: readonly { branchId: string }[]) => rows.length > 0 && !rows.some((r) => r.branchId === place.branchId);
  return {
    /** the name, and its branch when it is not the shell's */
    label: (name: string, branchId: string) => (branchId === place.shell || !place.names[branchId] ? name : `${name} — ${place.names[branchId]}`),
    /** the line under an EMPTY field whose list has nothing of the document's branch */
    warehouseHint: (value: string, rows: readonly { branchId: string }[]) => (!value && none(rows) ? t("noWarehouse", { branch }) : undefined),
    boxHint: (value: string, rows: readonly { branchId: string }[]) => (!value && none(rows) ? t("noBox", { branch }) : undefined),
    chooseWarehouse: t("chooseWarehouse"),
    chooseBox: t("chooseBox"),
    chooseBranch: t("chooseBranch"),
  };
}
