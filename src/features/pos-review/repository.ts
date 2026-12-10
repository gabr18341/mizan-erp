import "server-only";
import { createServerClient } from "@/lib/supabase/server";
import { ok } from "@/lib/actions/result";
import type { ActionResult } from "@/lib/actions/result";
import { ISSUE_LIST_CAP, docFigures, issueCodes, resolveError } from "@/lib/pos/sync-issues";
import type { ResolveAction } from "@/lib/pos/sync-issues";
import type { Json } from "@/types/database";
import type { IssueCounts, IssueDetail, IssueDocType, IssueKind, IssueNames, IssuePerson, IssueResolution, IssueRow, IssueStatus, IssueTab } from "@/types/pos-review";

// The POS sync issues under RLS: sync_issues_select lets a member read the issues of the branches they cover while holding
// pos.sync.resolve (migration 20270112000006); everyone else reads none. Only the board's columns are read; the device payload holds no cost.

function readFailed(what: string, error: { code?: string }): never {
  console.error("read failed", { what, code: error.code });
  throw new Error(`read failed: ${what}`);
}

const ISSUE_COLUMNS = "id,branch_id,terminal_id,doc_type,client_uuid,kind,status,error_code,error_detail,payload,device_payload,uploader_member_id,invoice_id,created_at,resolved_at,resolved_by_member_id,resolution,resolution_note";

/** One sync_issues row as the database returns it (the columns above). */
export type IssueRecord = {
  id: string; branch_id: string; terminal_id: string; doc_type: string; client_uuid: string; kind: string; status: string; error_code: string;
  error_detail: Json | null; payload: Json; device_payload: Json; uploader_member_id: string; invoice_id: string | null; created_at: string;
  resolved_at: string | null; resolved_by_member_id: string | null; resolution: string | null; resolution_note: string | null;
};

const isRecord = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);

/**
 * A row of the board from a sync_issues record. The figures come from the payload LAST posted or tried (a corrected retry), the codes from
 * the issue. `terminals` names the terminals, `shiftCashiers` the cashier of a shift by its id (a movement or a close acts for it),
 * `invoiceNumbers` the number of a posted invoice.
 */
export function issueRowOf(r: IssueRecord, terminals: Map<string, string>, shiftCashiers: Map<string, string>, invoiceNumbers: Map<string, string | null>): IssueRow {
  const docType = r.doc_type as IssueDocType;
  const f = docFigures(docType, r.payload);
  const posted = r.invoice_id ? invoiceNumbers.get(r.invoice_id) ?? null : null;
  return {
    id: r.id, branchId: r.branch_id, terminalId: r.terminal_id, terminal: terminals.get(r.terminal_id) ?? null,
    docType, kind: r.kind as IssueKind, status: r.status as IssueStatus, createdAt: r.created_at,
    codes: issueCodes(r.kind as IssueKind, r.error_code, r.error_detail),
    number: posted ?? f.number, amount: f.amount,
    cashierMemberId: f.cashierMemberId ?? (f.shiftClientUuid ? shiftCashiers.get(f.shiftClientUuid) ?? null : null),
    uploaderMemberId: r.uploader_member_id, invoiceId: r.invoice_id,
    resolution: (r.resolution as IssueResolution | null) ?? null, resolvedAt: r.resolved_at, resolvedByMemberId: r.resolved_by_member_id,
    resolutionNote: r.resolution_note,
  };
}

async function decorate(db: Awaited<ReturnType<typeof createServerClient>>, companyId: string, records: IssueRecord[]) {
  const terminalIds = [...new Set(records.map((r) => r.terminal_id))];
  const shiftIds = [...new Set(records.map((r) => docFigures(r.doc_type as IssueDocType, r.payload).shiftClientUuid).filter((x): x is string => !!x))];
  const invoiceIds = [...new Set(records.map((r) => r.invoice_id).filter((x): x is string => !!x))];
  const [terms, shifts, invoices] = await Promise.all([
    terminalIds.length ? db.from("pos_terminals").select("id,code,name").eq("company_id", companyId).in("id", terminalIds) : null,
    shiftIds.length ? db.from("pos_shifts").select("id,cashier_member_id,opened_at,status,closed_at").eq("company_id", companyId).in("id", shiftIds) : null,
    invoiceIds.length ? db.from("sales_invoices").select("id,number").eq("company_id", companyId).in("id", invoiceIds) : null,
  ]);
  if (terms?.error) readFailed("pos_terminals", terms.error);
  if (shifts?.error) readFailed("pos_shifts", shifts.error);
  if (invoices?.error) readFailed("sales_invoices", invoices.error);
  return {
    terminals: new Map((terms?.data ?? []).map((t) => [t.id, `${t.code} · ${t.name}`])),
    shiftRows: shifts?.data ?? [],
    shiftCashiers: new Map((shifts?.data ?? []).map((s) => [s.id, s.cashier_member_id])),
    invoiceNumbers: new Map((invoices?.data ?? []).map((i) => [i.id, i.number])),
  };
}

export const posReviewRepo = {
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },

  /** One view of the board: open rejected (oldest first: they hold a till's queue), open reviews (oldest first), or closed (latest first). */
  async list(companyId: string, tab: IssueTab, branchId: string | null, before: string | null = null): Promise<IssueRow[]> {
    const db = await createServerClient();
    let q = db.from("sync_issues").select(ISSUE_COLUMNS).eq("company_id", companyId);
    if (branchId) q = q.eq("branch_id", branchId);
    if (tab === "done") {
      // keyset paging of the closed history (round 1, m2): the next page starts before the last row's resolution time
      q = q.neq("status", "open");
      if (before) q = q.lt("resolved_at", before);
      q = q.order("resolved_at", { ascending: false }).order("id", { ascending: false });
    } else {
      q = q.eq("status", "open").eq("kind", tab).order("created_at", { ascending: true });
    }
    const { data, error } = await q.limit(ISSUE_LIST_CAP);
    if (error) readFailed("sync_issues", error);
    const records = (data ?? []) as IssueRecord[];
    const d = await decorate(db, companyId, records);
    return records.map((r) => issueRowOf(r, d.terminals, d.shiftCashiers, d.invoiceNumbers));
  },

  /** How many issues are open, of each kind (the board's tabs, the hub card). */
  async counts(companyId: string, branchId: string | null): Promise<IssueCounts> {
    const db = await createServerClient();
    const count = async (kind: IssueKind) => {
      let q = db.from("sync_issues").select("id", { count: "exact", head: true }).eq("company_id", companyId).eq("status", "open").eq("kind", kind);
      if (branchId) q = q.eq("branch_id", branchId);
      const { count: n, error } = await q;
      if (error) readFailed("sync_issues count", error);
      return n ?? 0;
    };
    const [rejected, review] = await Promise.all([count("rejected"), count("review")]);
    return { rejected, review };
  },

  async issue(companyId: string, id: string): Promise<IssueDetail | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("sync_issues").select(ISSUE_COLUMNS).eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("sync_issue", error);
    if (!data) return null;
    const r = data as IssueRecord;
    const d = await decorate(db, companyId, [r]);
    const row = issueRowOf(r, d.terminals, d.shiftCashiers, d.invoiceNumbers);
    const s = d.shiftRows[0];
    return {
      ...row, clientUuid: r.client_uuid, errorCode: r.error_code, errorDetail: r.error_detail,
      devicePayload: isRecord(r.device_payload) ? r.device_payload : {},
      shift: s ? { id: s.id, cashierMemberId: s.cashier_member_id, openedAt: s.opened_at, status: s.status, closedAt: s.closed_at } : null,
    };
  },

  /** The open review of a posted invoice, if the reader may see it (none without pos.sync.resolve at its branch). */
  async openReviewOf(companyId: string, invoiceId: string): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("sync_issues").select("id").eq("company_id", companyId).eq("invoice_id", invoiceId)
      .eq("kind", "review").eq("status", "open").limit(1).maybeSingle();
    if (error) readFailed("invoice review", error);
    return data?.id ?? null;
  },

  /** The company's members as the board names them (the e-mail, else the role). No secret column is selected. */
  async people(companyId: string): Promise<Record<string, IssuePerson>> {
    const db = await createServerClient();
    const { data, error } = await db.from("company_members").select("id,invited_email,role").eq("company_id", companyId);
    if (error) readFailed("company_members", error);
    return Object.fromEntries((data ?? []).map((m) => [m.id, { email: m.invited_email, role: m.role }]));
  },

  /** What a device document names (items and all their units, customers, batches, a drawer movement's account). Names only, never cost. */
  async names(companyId: string, ids: { items: string[]; customers: string[]; batches: string[]; accounts: string[] }): Promise<IssueNames> {
    const db = await createServerClient();
    const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    const only = (xs: string[]) => [...new Set(xs.filter((x) => uuid.test(x)))];
    const items = only(ids.items);
    const customers = only(ids.customers);
    const batches = only(ids.batches);
    const accounts = only(ids.accounts);
    const [it, iu, cu, ba, ac] = await Promise.all([
      items.length ? db.from("items").select("id,code,name_ar,name_en,track_batches").eq("company_id", companyId).in("id", items) : null,
      items.length ? db.from("item_units").select("id,item_id,units(name_ar,name_en)").eq("company_id", companyId).in("item_id", items) : null,
      customers.length ? db.from("customers").select("id,code,name").eq("company_id", companyId).in("id", customers) : null,
      batches.length ? db.from("batches").select("id,batch_no,expiry_date").eq("company_id", companyId).in("id", batches) : null,
      accounts.length ? db.from("accounts").select("id,code,name_ar").eq("company_id", companyId).in("id", accounts) : null,
    ]);
    if (it?.error) readFailed("items", it.error);
    if (iu?.error) readFailed("item_units", iu.error);
    if (cu?.error) readFailed("customers", cu.error);
    if (ba?.error) readFailed("batches", ba.error);
    // an account the reader may not see is shown by its id's absence ("—"), never an error page
    return {
      items: Object.fromEntries((it?.data ?? []).map((i) => [i.id, { code: i.code, nameAr: i.name_ar, nameEn: i.name_en, trackBatches: i.track_batches }])),
      itemUnits: Object.fromEntries((iu?.data ?? []).map((u) => {
        const unit = u.units as { name_ar: string; name_en: string | null } | null;
        return [u.id, { itemId: u.item_id, nameAr: unit?.name_ar ?? "", nameEn: unit?.name_en ?? null }];
      })),
      customers: Object.fromEntries((cu?.data ?? []).map((c) => [c.id, { code: c.code, name: c.name }])),
      batches: Object.fromEntries((ba?.data ?? []).map((b) => [b.id, { batchNo: b.batch_no, expiry: b.expiry_date }])),
      accounts: ac?.error ? {} : Object.fromEntries((ac?.data ?? []).map((a) => [a.id, { code: a.code, nameAr: a.name_ar }])),
    };
  },

  /**
   * Who may close a review at `branchId`: active members whose role grants EVERY one of `permissions` by default and who cover the
   * branch. A hint (company overrides are not readable by every member): the RPC decides.
   */
  async holders(companyId: string, branchId: string, permissions: string[]): Promise<{ memberId: string; email: string | null; role: string }[]> {
    const db = await createServerClient();
    const roles = await db.from("role_permissions").select("role_code,permission").in("permission", permissions);
    if (roles.error) readFailed("role_permissions", roles.error);
    const byRole = new Map<string, Set<string>>();
    for (const r of roles.data ?? []) byRole.set(r.role_code, (byRole.get(r.role_code) ?? new Set()).add(r.permission));
    const codes = [...byRole].filter(([, p]) => permissions.every((x) => p.has(x))).map(([r]) => r);
    if (codes.length === 0) return [];
    const [members, links] = await Promise.all([
      db.from("company_members").select("id,user_id,invited_email,role,all_branches").eq("company_id", companyId).eq("status", "active").in("role", codes),
      db.from("member_branches").select("member_id").eq("company_id", companyId).eq("branch_id", branchId),
    ]);
    if (members.error) readFailed("company_members", members.error);
    if (links.error) readFailed("member_branches", links.error);
    const covered = new Set((links.data ?? []).map((l) => l.member_id));
    return (members.data ?? []).filter((m) => m.user_id && (m.all_branches || covered.has(m.id))).map((m) => ({ memberId: m.id, email: m.invited_email, role: m.role }));
  },

  /** sync_issue_resolve with the user's session (the RPC authorizes, audits and decides). Errors: resolveError. */
  async resolve(companyId: string, issueId: string, action: ResolveAction, payload: Json | null, reason: string | null): Promise<ActionResult<Json>> {
    const db = await createServerClient();
    const { data, error, status } = await db.rpc("sync_issue_resolve", {
      p_company_id: companyId, p_issue_id: issueId, p_action: action,
      ...(payload !== null ? { p_payload: payload } : {}), ...(reason ? { p_reason: reason } : {}),
    });
    if (error) {
      const res = resolveError({ ...error, status });
      // never log the payload or the reason: amounts, customers and names
      if (!res.ok && res.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
      return res;
    }
    return ok((data ?? null) as Json);
  },
};

export type PosReviewRepo = typeof posReviewRepo;
