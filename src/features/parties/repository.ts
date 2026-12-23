import "server-only";
import { createServerClient } from "@/lib/supabase/server";
import { recordedAs } from "@/lib/supabase/recorded";
import { ok, toActionError } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import type { Json } from "@/types/database";
import type { PartyCategory, PartyCategoryKind } from "@/types/party";

function readFailed(what: string, error: { code?: string }): never {
  console.error("read failed", { what, code: error.code });
  throw new Error(`read failed: ${what}`);
}

export const partiesRepo = {
  recordedAs,
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },

  /** party_category_upsert (20270123000001): {id, kind, name_ar, name_en, is_active, created}. */
  async upsertCategory(companyId: string, payload: Json): Promise<ActionResult<Json>> {
    const db = await createServerClient();
    const { data, error, status } = await db.rpc("party_category_upsert", { p_company_id: companyId, p_category: payload });
    if (!error) return ok(data);
    const mapped = toActionError({ ...error, status });
    if (mapped.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
    return { ok: false, code: mapped.code, ...(mapped.detail === undefined ? {} : { detail: mapped.detail }) };
  },

  /** The categories of one kind, the stopped ones too, by name (RLS: a customer category for every member, a supplier's for who reads suppliers). */
  async categories(companyId: string, kind: PartyCategoryKind): Promise<PartyCategory[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("party_categories").select("id,name_ar,name_en,is_active").eq("company_id", companyId).eq("kind", kind).order("name_ar").order("id");
    if (error) readFailed("party categories", error);
    return (data ?? []).map((c) => ({ id: c.id, kind, nameAr: c.name_ar, nameEn: c.name_en, isActive: c.is_active }));
  },
};
