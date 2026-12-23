import "server-only";
import { checkedPost } from "@/lib/actions/negative-cash";
import type { CashConfirm } from "@/lib/actions/negative-cash";
import type { PostgrestError, SupabaseClient } from "@supabase/supabase-js";
import { createServerClient } from "@/lib/supabase/server";
import { madeSince, recordedAs, recordedUnder } from "@/lib/supabase/recorded";
import { fail, ok, toActionError } from "@/lib/actions/result";
import type { ActionResult, Warning } from "@/lib/actions/result";
import type { Database, Json } from "@/types/database";
import type {
  AdvanceDetail, AttendanceDay, ComponentAmount, Department, EmployeeComponent, EmployeeIdentity, EmployeeRow, HrSettings, Installment, LeaveType,
  PayComponent, PayrollLine, RunDetail, RunRow, SalaryRow,
} from "@/types/hr";
import type { PrintSource, SharedPayslip } from "@/types/share";

type Db = SupabaseClient<Database>;
type Rpc = { data: Json | null; error: PostgrestError | null; status?: number };

/** One HR RPC with the user's session client (RLS and the RPC's own authorization apply). Payload warnings become ActionResult warnings. */
async function call(run: (db: Db) => PromiseLike<Rpc>): Promise<ActionResult<Json>> {
  const db = await createServerClient();
  const { data, error, status } = await run(db);
  if (error) {
    const mapped = toActionError({ ...error, status });
    // never log arguments or details: they hold names, phones and pay
    if (mapped.code === "UNKNOWN") console.error("rpc failed", { code: error.code, status });
    return fail(mapped.code, mapped.detail);
  }
  const raw = (data as { warnings?: unknown } | null)?.warnings;
  const warnings: Warning[] = Array.isArray(raw)
    ? raw.filter((w): w is { code: string } => !!w && typeof (w as { code?: unknown }).code === "string").map((w) => ({ code: w.code, detail: w }))
    : [];
  return ok(data ?? null, warnings);
}

function readFailed(what: string, error: { code?: string }): never {
  console.error("read failed", { what, code: error.code });
  throw new Error(`read failed: ${what}`);
}

const n = (v: unknown) => (v === null || v === undefined ? 0 : Number(v));
type EmpRow = Database["public"]["Tables"]["employees"]["Row"];
const employeeRow = (e: EmpRow): EmployeeRow => ({
  id: e.id, code: e.code, fullName: e.full_name, phone: e.phone, branchId: e.branch_id, departmentId: e.department_id, jobTitle: e.job_title,
  memberId: e.member_id, payMethod: e.pay_method as EmployeeRow["payMethod"], hiredOn: e.hired_on, endedOn: e.ended_on,
  status: e.status as EmployeeRow["status"], notes: e.notes, bankAccount: e.bank_account_display,
});
const runRow = (r: Database["public"]["Tables"]["payroll_runs"]["Row"]): RunRow => ({
  id: r.id, number: r.number, month: r.month, branchId: r.branch_id, kind: r.kind as RunRow["kind"], correctsRunId: r.corrects_run_id,
  status: r.status as RunRow["status"], exchangeRate: r.exchange_rate === null ? null : Number(r.exchange_rate), reason: r.reason,
  cancelReason: r.cancel_reason, approvedAt: r.approved_at,
});

export const hrRepo = {
  recordedUnder,
  madeSince,
  recordedAs,
  async currentUserId(): Promise<string | null> {
    const db = await createServerClient();
    const { data, error } = await db.auth.getClaims();
    return error || !data?.claims.sub ? null : data.claims.sub;
  },

  // ------------------------------------------------------------ reads (RLS decides what each member sees)
  async employees(companyId: string, opts: { status?: "active" | "ended" | "all"; q?: string; branchId?: string; departmentId?: string; limit?: number } = {}): Promise<EmployeeRow[]> {
    const db = await createServerClient();
    let q = db.from("employees").select("*").eq("company_id", companyId);
    if (opts.status === "active" || opts.status === undefined) q = q.eq("status", "active");
    else if (opts.status === "ended") q = q.eq("status", "ended");
    if (opts.branchId) q = q.eq("branch_id", opts.branchId);
    if (opts.departmentId) q = q.eq("department_id", opts.departmentId);
    const term = opts.q?.trim().replace(/[%_,()]/g, " ").trim();
    if (term) q = q.or(`full_name.ilike.%${term}%,code.ilike.%${term}%,phone.ilike.%${term}%`);
    const { data, error } = await q.order("code").limit(opts.limit ?? 1000);
    if (error) readFailed("employees", error);
    return (data ?? []).map(employeeRow);
  },
  /** The names of these employees, those the member may read (RLS). */
  async employeeNames(companyId: string, ids: string[]): Promise<Map<string, string>> {
    const db = await createServerClient();
    const out = new Map<string, string>();
    for (let i = 0; i < ids.length; i += 200) {
      const { data, error } = await db.from("employees").select("id,full_name").eq("company_id", companyId).in("id", ids.slice(i, i + 200));
      if (error) readFailed("employee names", error);
      for (const e of data ?? []) out.set(e.id, e.full_name);
    }
    return out;
  },
  async employee(companyId: string, id: string): Promise<EmployeeRow | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("employees").select("*").eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("employee", error);
    return data ? employeeRow(data) : null;
  },
  async departments(companyId: string): Promise<Department[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("departments").select("id,name_ar,is_active").eq("company_id", companyId).order("name_ar");
    if (error) readFailed("departments", error);
    return (data ?? []).map((d) => ({ id: d.id, nameAr: d.name_ar, isActive: d.is_active }));
  },
  async leaveTypes(companyId: string): Promise<LeaveType[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("leave_types").select("id,code,name_ar,name_en,annual_days,paid,is_active").eq("company_id", companyId).order("code");
    if (error) readFailed("leave types", error);
    return (data ?? []).map((t) => ({ id: t.id, code: t.code, nameAr: t.name_ar, nameEn: t.name_en, annualDays: t.annual_days, paid: t.paid, isActive: t.is_active }));
  },
  async settings(companyId: string): Promise<HrSettings | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("hr_settings").select("absence_divisor,overtime_rate,late_rule").eq("company_id", companyId).maybeSingle();
    if (error) readFailed("hr settings", error);
    if (!data) return null;
    const rule = (data.late_rule ?? {}) as { grace_minutes?: unknown; unit?: unknown };
    return {
      absenceDivisor: data.absence_divisor, overtimeRate: Number(data.overtime_rate),
      lateRule: { graceMinutes: typeof rule.grace_minutes === "number" ? rule.grace_minutes : 0, unit: rule.unit === "hour" ? "hour" : "minute" },
    };
  },
  async payComponents(companyId: string): Promise<PayComponent[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("pay_components").select("id,code,name_ar,kind,calc,rate,is_active").eq("company_id", companyId).order("code");
    if (error) readFailed("pay components", error);
    return (data ?? []).map((c) => ({ id: c.id, code: c.code, nameAr: c.name_ar, kind: c.kind as PayComponent["kind"], calc: c.calc as PayComponent["calc"], rate: n(c.rate), isActive: c.is_active }));
  },
  /** The salary history (hr.payroll.view: RLS gives nobody else a row). */
  async salaries(companyId: string, employeeId: string): Promise<SalaryRow[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("employee_salary").select("id,effective_from,basic,currency").eq("company_id", companyId).eq("employee_id", employeeId)
      .order("effective_from", { ascending: false });
    if (error) readFailed("employee salary", error);
    return (data ?? []).map((s) => ({ id: s.id, effectiveFrom: s.effective_from, basic: n(s.basic), currency: s.currency as SalaryRow["currency"] }));
  },
  /** The identity (M4): hr.employees.manage at the employee's branch - RLS gives nobody else the row; null when none is recorded. */
  async identity(companyId: string, employeeId: string): Promise<EmployeeIdentity | null> {
    const db = await createServerClient();
    const { data, error } = await db.from("employee_identity")
      .select("id_type,id_number,id_expiry,nationality,date_of_birth,gender,social_insurance_no").eq("company_id", companyId).eq("employee_id", employeeId).maybeSingle();
    if (error) readFailed("employee identity", error);
    if (!data) return null;
    return {
      idType: data.id_type as EmployeeIdentity["idType"], idNumber: data.id_number, idExpiry: data.id_expiry, nationality: data.nationality,
      dateOfBirth: data.date_of_birth, gender: data.gender as EmployeeIdentity["gender"], socialInsuranceNo: data.social_insurance_no,
    };
  },
  async employeeComponents(companyId: string, employeeId: string): Promise<EmployeeComponent[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("employee_components").select("id,component_id,rate,effective_from,effective_to").eq("company_id", companyId)
      .eq("employee_id", employeeId).order("effective_from", { ascending: false });
    if (error) readFailed("employee components", error);
    return (data ?? []).map((c) => ({ id: c.id, componentId: c.component_id, rate: c.rate === null ? null : n(c.rate), effectiveFrom: c.effective_from, effectiveTo: c.effective_to }));
  },
  /** The stored exceptions of one day (q6), in the caller's branches (RLS). */
  async attendanceDay(companyId: string, day: string): Promise<AttendanceDay[]> {
    const db = await createServerClient();
    const { data, error } = await db.from("attendance_days").select("employee_id,day,status,leave_type_id,late_minutes,overtime_hours,note")
      .eq("company_id", companyId).eq("day", day);
    if (error) readFailed("attendance", error);
    return (data ?? []).map((a) => ({
      employeeId: a.employee_id, day: a.day, status: a.status as AttendanceDay["status"], leaveTypeId: a.leave_type_id, lateMinutes: a.late_minutes,
      overtimeHours: n(a.overtime_hours), note: a.note,
    }));
  },
  async advance(companyId: string, id: string): Promise<AdvanceDetail | null> {
    const db = await createServerClient();
    const { data: a, error } = await db.from("employee_advances").select("*").eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("advance", error);
    if (!a) return null;
    const [inst, emp] = await Promise.all([
      db.from("advance_installments").select("id,seq,month,amount,status,postpone_reason").eq("company_id", companyId).eq("advance_id", id).order("seq"),
      db.from("employees").select("code,full_name").eq("company_id", companyId).eq("id", a.employee_id).maybeSingle(),
    ]);
    if (inst.error) readFailed("installments", inst.error);
    const schedule: Installment[] = (inst.data ?? []).map((i) => ({ id: i.id, seq: i.seq, month: i.month, amount: n(i.amount), status: i.status as Installment["status"], postponeReason: i.postpone_reason }));
    return {
      id: a.id, number: a.number, employeeId: a.employee_id, employeeName: emp.data?.full_name ?? "", employeeCode: emp.data?.code ?? "", branchId: a.branch_id,
      advanceDate: a.advance_date, amount: n(a.amount), installments: a.installments, installmentAmount: n(a.installment_amount), startMonth: a.start_month,
      status: a.status as AdvanceDetail["status"], notes: a.notes, voucherId: a.voucher_id, payrollLineId: a.payroll_line_id ?? null, schedule,
    };
  },
  /** With a branch: its runs and those of every branch (branch_id null), which pay its employees too. */
  async runs(companyId: string, opts: { branchId?: string | null; limit?: number } = {}): Promise<RunRow[]> {
    const db = await createServerClient();
    let q = db.from("payroll_runs").select("*").eq("company_id", companyId);
    if (opts.branchId) q = q.or(`branch_id.eq.${opts.branchId},branch_id.is.null`);
    const { data, error } = await q.order("month", { ascending: false }).order("created_at", { ascending: false }).limit(opts.limit ?? 60);
    if (error) readFailed("payroll runs", error);
    return (data ?? []).map(runRow);
  },
  async run(companyId: string, id: string): Promise<RunDetail | null> {
    const db = await createServerClient();
    const { data: r, error } = await db.from("payroll_runs").select("*").eq("company_id", companyId).eq("id", id).maybeSingle();
    if (error) readFailed("payroll run", error);
    if (!r) return null;
    const [lines, corrections, corrected] = await Promise.all([
      db.from("payroll_lines").select("*").eq("company_id", companyId).eq("run_id", id),
      db.from("payroll_runs").select("id,number,status").eq("company_id", companyId).eq("corrects_run_id", id).order("created_at"),
      r.corrects_run_id ? db.from("payroll_runs").select("number").eq("company_id", companyId).eq("id", r.corrects_run_id).maybeSingle() : Promise.resolve({ data: null, error: null }),
    ]);
    if (lines.error) readFailed("payroll lines", lines.error);
    if (corrections.error) readFailed("payroll corrections", corrections.error);
    if (corrected.error) readFailed("payroll corrected run", corrected.error);
    const lineIds = (lines.data ?? []).map((l) => l.id);
    const empIds = [...new Set((lines.data ?? []).map((l) => l.employee_id))];
    const [emps, adjs] = await Promise.all([
      empIds.length ? db.from("employees").select("id,code,full_name,phone").eq("company_id", companyId).in("id", empIds) : Promise.resolve({ data: [], error: null }),
      lineIds.length ? db.from("payroll_adjustments").select("id,line_id,kind,amount,reason,created_at").eq("company_id", companyId).in("line_id", lineIds).order("created_at")
        : Promise.resolve({ data: [], error: null }),
    ]);
    if (emps.error) readFailed("payroll employees", emps.error); // printed: a run without its names, or its additions, would be a wrong paper
    if (adjs.error) readFailed("payroll adjustments", adjs.error);
    const byEmp = new Map((emps.data ?? []).map((e) => [e.id, e]));
    const out: PayrollLine[] = (lines.data ?? []).map((l) => {
      const e = byEmp.get(l.employee_id);
      return {
        id: l.id, employeeId: l.employee_id, employeeCode: e?.code ?? "", fullName: e?.full_name ?? "", phone: e?.phone ?? null, branchId: l.branch_id,
        salaryCurrency: l.salary_currency as PayrollLine["salaryCurrency"], salaryBasic: n(l.salary_basic), daysServed: l.days_served, absentDays: n(l.absent_days),
        lateMinutes: l.late_minutes, overtimeHours: n(l.overtime_hours), basic: n(l.basic), allowances: n(l.allowances), deductions: n(l.deductions),
        employerContributions: n(l.employer_contributions), absence: n(l.absence), late: n(l.late), overtime: n(l.overtime), advances: n(l.advances),
        adjustments: n(l.adjustments), net: n(l.net), paidAmount: n(l.paid_amount),
        components: ((l.components ?? []) as unknown as ComponentAmount[]).map((c) => ({ ...c, amount: n(c.amount) })),
        adjustmentRows: (adjs.data ?? []).filter((a) => a.line_id === l.id).map((a) => ({ id: a.id, kind: a.kind as PayrollLine["adjustmentRows"][number]["kind"], amount: n(a.amount), reason: a.reason })),
      };
    }).sort((a, b) => (a.employeeCode < b.employeeCode ? -1 : a.employeeCode > b.employeeCode ? 1 : 0));
    return {
      ...runRow(r), sellerSnapshot: r.seller_snapshot, lines: out, correctsRunNumber: (corrected.data as { number?: string } | null)?.number ?? null,
      corrections: (corrections.data ?? []).map((c) => ({ id: c.id, number: c.number, status: c.status as RunRow["status"] })),
    };
  },
  /**
   * One payslip printed inside the app: what its share link holds (no bank account, no id, no employer contribution, no reason of an addition)
   * from an approved or paid run, under the member's RLS (hr.payroll.view at the line's branch). `runId` = the way back to the run.
   */
  async payslipPaper(companyId: string, lineId: string): Promise<(PrintSource & { runId: string }) | null> {
    const db = await createServerClient();
    const { data: l, error } = await db.from("payroll_lines")
      .select("run_id,employee_id,branch_id,salary_currency,salary_basic,days_served,absent_days,late_minutes,overtime_hours,basic,absence,late,overtime,allowances,deductions,adjustments,advances,net,paid_amount,components")
      .eq("company_id", companyId).eq("id", lineId).maybeSingle();
    if (error) readFailed("printed payslip", error);
    if (!l) return null;
    const [run, emp, branch, adjs] = await Promise.all([
      db.from("payroll_runs").select("number,month,kind,status,seller_snapshot").eq("company_id", companyId).eq("id", l.run_id).maybeSingle(),
      db.from("employees").select("full_name,code").eq("company_id", companyId).eq("id", l.employee_id).maybeSingle(),
      db.from("branches").select("name_ar,name_en,address,phone").eq("company_id", companyId).eq("id", l.branch_id).maybeSingle(),
      db.from("payroll_adjustments").select("kind,amount").eq("company_id", companyId).eq("line_id", lineId).order("created_at").order("id"),
    ]);
    if (run.error) readFailed("printed payslip run", run.error);
    if (branch.error) readFailed("printed payslip branch", branch.error);
    if (adjs.error) readFailed("printed payslip adjustments", adjs.error);
    const r = run.data;
    if (!r || (r.status !== "approved" && r.status !== "paid")) return null; // a draft or cancelled run has no payslip
    if (emp.error || !emp.data) readFailed("printed payslip employee", emp.error ?? {});
    const parts = ((l.components ?? []) as unknown as ComponentAmount[]).filter((c) => c.kind === "allowance" || c.kind === "deduction")
      .sort((a, b) => (a.kind !== b.kind ? (a.kind === "allowance" ? -1 : 1) : a.code < b.code ? -1 : a.code > b.code ? 1 : 0));
    const doc: Omit<SharedPayslip, "company"> = {
      type: "payslip", branch: branch.data, employee: { name: emp.data.full_name, code: emp.data.code },
      document: {
        number: r.number, month: r.month.slice(0, 7), kind: r.kind as SharedPayslip["document"]["kind"], status: r.status, currency: "SDG",
        salary_currency: l.salary_currency as "SDG" | "USD", salary_basic: l.salary_basic, days_served: l.days_served, absent_days: l.absent_days, late_minutes: l.late_minutes,
        overtime_hours: l.overtime_hours, basic: l.basic, absence: l.absence, late: l.late, overtime: l.overtime, allowances: l.allowances, deductions: l.deductions,
        adjustments: l.adjustments, advances: l.advances, net: l.net, paid_amount: l.paid_amount,
      },
      lines: parts.map((c) => ({ kind: c.kind, code: c.code, name_ar: c.name_ar, amount: n(c.amount) })) as SharedPayslip["lines"],
      adjustments: (adjs.data ?? []).map((a) => ({ kind: a.kind, amount: a.amount })) as SharedPayslip["adjustments"],
    };
    return { runId: l.run_id, seller: r.seller_snapshot, partial: false, doc };
  },
  /** Does the company pay anyone through a payroll (the «دفعت مصروف» hint for 5214)? What the caller can read under RLS. */
  async hasPayroll(companyId: string): Promise<boolean> {
    const db = await createServerClient();
    const [runs, emps] = await Promise.all([
      db.from("payroll_runs").select("id").eq("company_id", companyId).neq("status", "cancelled").limit(1),
      db.from("employees").select("id").eq("company_id", companyId).eq("status", "active").limit(1),
    ]);
    return (runs.data?.length ?? 0) > 0 || (emps.data?.length ?? 0) > 0;
  },
  async companyZone(companyId: string): Promise<string> {
    const db = await createServerClient();
    const { data } = await db.from("companies").select("timezone").eq("id", companyId).maybeSingle();
    return data?.timezone ?? "Africa/Khartoum";
  },

  // ------------------------------------------------------------ employees (20270120000007)
  employeeUpsert: (companyId: string, p: Json) => call((db) => db.rpc("employee_upsert", { p_company_id: companyId, p_employee: p })),
  salarySet: (companyId: string, employeeId: string, p: Json) => call((db) => db.rpc("employee_salary_set", { p_company_id: companyId, p_employee_id: employeeId, p_salary: p })),
  identitySet: (companyId: string, p: Json) => call((db) => db.rpc("employee_identity_set", { p_company_id: companyId, p_identity: p })),   // M4
  componentSet: (companyId: string, employeeId: string, p: Json) => call((db) => db.rpc("employee_component_set", { p_company_id: companyId, p_employee_id: employeeId, p_component: p })),
  payComponentUpsert: (companyId: string, p: Json) => call((db) => db.rpc("pay_component_upsert", { p_company_id: companyId, p_component: p })),
  importValidate: (companyId: string, rows: Json) => call((db) => db.rpc("import_employees_validate", { p_company_id: companyId, p_rows: rows })),
  importApply: (companyId: string, body: Json) => call((db) => db.rpc("import_employees_apply", { p_company_id: companyId, p_rows: body })),

  // ------------------------------------------------------------ attendance
  attendanceRecord: (companyId: string, rows: Json) => call((db) => db.rpc("attendance_record", { p_company_id: companyId, p_rows: rows })),
  attendanceImport: (companyId: string, body: Json) => call((db) => db.rpc("attendance_import", { p_company_id: companyId, p_rows: body })),

  // ------------------------------------------------------------ advances
  // paid from a box: through cash_checked_post, which asks before the box goes below zero
  advanceCreate: (companyId: string, p: Json, confirm?: CashConfirm) => call((db) => db.rpc("cash_checked_post", checkedPost(companyId, "advance_create", { advance: p }, confirm))),
  installmentPostpone: (companyId: string, installmentId: string, reason: string) =>
    call((db) => db.rpc("advance_installment_postpone", { p_company_id: companyId, p_installment_id: installmentId, p_reason: reason })),
  advanceCancel: (companyId: string, advanceId: string, reason: string) => call((db) => db.rpc("advance_cancel", { p_company_id: companyId, p_advance_id: advanceId, p_reason: reason })),
  voucherCancel: (companyId: string, voucherId: string, reason: string) => call((db) => db.rpc("voucher_cancel", { p_company_id: companyId, p_voucher_id: voucherId, p_reason: reason })),

  // ------------------------------------------------------------ payroll (20270120000008)
  runCreate: (companyId: string, month: string, branchId: string | null) =>
    call((db) => db.rpc("payroll_run_create", { p_company_id: companyId, p_month: month, ...(branchId ? { p_branch_id: branchId } : {}) })),
  runRecalculate: (companyId: string, runId: string) => call((db) => db.rpc("payroll_run_recalculate", { p_company_id: companyId, p_run_id: runId })),
  lineAdjust: (companyId: string, lineId: string, p: Json) => call((db) => db.rpc("payroll_line_adjust", { p_company_id: companyId, p_line_id: lineId, p_adjustment: p })),
  runApprove: (companyId: string, runId: string) => call((db) => db.rpc("payroll_run_approve", { p_company_id: companyId, p_run_id: runId })),
  runPay: (companyId: string, runId: string, boxId: string, employeeIds: string[] | null, confirm?: CashConfirm) =>
    call((db) => db.rpc("cash_checked_post", checkedPost(companyId, "payroll_run_pay", { run_id: runId, cash_account_id: boxId, employee_ids: employeeIds ?? undefined }, confirm))),
  runCancel: (companyId: string, runId: string, reason: string) => call((db) => db.rpc("payroll_run_cancel", { p_company_id: companyId, p_run_id: runId, p_reason: reason })),
  runCorrect: (companyId: string, runId: string, reason: string) => call((db) => db.rpc("payroll_run_correct", { p_company_id: companyId, p_run_id: runId, p_reason: reason })),
  /** The payslip's public link (share_link_create 'payslip': 7 days, 20270120000009 B). */
  async payslipToken(companyId: string, lineId: string): Promise<ActionResult<{ token: string }>> {
    const res = await call((db) => db.rpc("share_link_create", { p_company_id: companyId, p_doc_type: "payslip", p_doc_id: lineId }));
    return res.ok ? ok({ token: String(res.data) }) : res;
  },

  // ------------------------------------------------------------ reports (20270120000009)
  report: (companyId: string, name: "payroll_summary" | "advances" | "attendance" | "leave_balances", filters: Json) =>
    call((db) => db.rpc(`report_${name}`, { p_company_id: companyId, p_filters: filters })),

  // ------------------------------------------------------------ settings (20270120000012)
  settingsSet: (companyId: string, p: Json) => call((db) => db.rpc("hr_settings_set", { p_company_id: companyId, p_settings: p })),
  leaveTypeUpsert: (companyId: string, p: Json) => call((db) => db.rpc("leave_type_upsert", { p_company_id: companyId, p_leave_type: p })),
  departmentUpsert: (companyId: string, p: Json) => call((db) => db.rpc("department_upsert", { p_company_id: companyId, p_department: p })),
};

export type HrRepo = typeof hrRepo;
