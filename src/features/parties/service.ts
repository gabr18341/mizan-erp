import "server-only";
import { nameKept } from "@/lib/actions/recorded";
import type { Json } from "@/types/database";
import { partiesRepo as repo } from "./repository";
import type { PartyCategoryInput } from "./schemas";

/** T009: the categories of customers and suppliers. One list, managed by who manages the parties of the kind (the RPC decides). */
export const partiesService = {
  currentUserId: repo.currentUserId,
  categories: repo.categories,
  saveCategory: async (i: PartyCategoryInput) => {
    const body = { id: i.id, request_id: i.requestId, kind: i.kind, name_ar: i.nameAr, name_en: i.nameEn, is_active: i.isActive };
    return nameKept(await repo.upsertCategory(i.companyId, Object.fromEntries(Object.entries(body).filter(([, v]) => v !== undefined)) as Json),
      (id) => repo.recordedAs("party_categories", i.companyId, id), i.nameAr, { unique: true });
  },
};
