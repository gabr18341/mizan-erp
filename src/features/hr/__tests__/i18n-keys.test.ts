import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";

// Every message an HR screen asks for exists in both languages (a missing key would show the key itself). T005 Task 12.
const ROOTS = ["src/features/hr/components", "src/app/(app)/[companyId]/hr"];

function files(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? files(join(dir, e.name)) : /\.tsx$/.test(e.name) ? [join(dir, e.name)] : []));
}
const get = (m: unknown, key: string): unknown => key.split(".").reduce<unknown>((o, k) => (o && typeof o === "object" ? (o as Record<string, unknown>)[k] : undefined), m);

/** Literal keys only: `t("x.y")` with the namespace of `const t = useTranslations("ns")` or of `[t, …] = await Promise.all([getTranslations("ns"), …])`. */
function used(): { file: string; key: string }[] {
  const out: { file: string; key: string }[] = [];
  // a file holds several components, each with its own `t`: every top-level function is read apart
  for (const file of ROOTS.flatMap(files)) for (const src of readFileSync(file, "utf8").split(/\n(?=(?:export )?(?:async )?function )/)) {
    const ns: Record<string, string> = {};
    for (const m of src.matchAll(/const (\w+) = (?:await )?(?:useTranslations|getTranslations)\("([^"]+)"\)/g)) ns[m[1]] = m[2];
    for (const m of src.matchAll(/const \[([\w, ]+)\] = await Promise\.all\(\[([\s\S]*?)\]\);/g)) {
      const names = m[1].split(",").map((s) => s.trim());
      const calls = [...m[2].matchAll(/getTranslations\(("([^"]*)")?\)|[\w.]+\(/g)].map((c) => (c[0].startsWith("getTranslations") ? c[2] ?? "" : null));
      names.forEach((n, i) => { if (typeof calls[i] === "string") ns[n] = calls[i] as string; });
    }
    for (const [v, n] of Object.entries(ns)) {
      for (const m of src.matchAll(new RegExp(`\\b${v}\\(\\s*"([^"]+)"`, "g"))) out.push({ file, key: n ? `${n}.${m[1]}` : m[1] });
    }
  }
  return out;
}


describe.each([["ar", ar], ["en", en]])("HR messages (%s)", (_name, messages) => {
  it("has every key the HR screens use", () => {
    const keys = used();
    expect(keys.length).toBeGreaterThan(250);
    const missing = keys.filter(({ key }) => typeof get(messages, key) !== "string").map((u) => `${u.key} (${u.file})`);
    expect(missing).toEqual([]);
  });
  it("has the words the screens build from data", () => {
    for (const k of ["attendance", "employees", "advances", "payroll", "reports", "settings"]) {
      expect(typeof get(messages, `hr.hub.${k}`)).toBe("string");
      expect(typeof get(messages, `hr.hub.${k}Desc`)).toBe("string");
    }
    for (const w of ["payroll", "employees", "advances", "attendance", "settings", "reports"]) {
      expect(typeof get(messages, `hr.who.${w}`)).toBe("string");
      expect(typeof get(messages, `hr.who.${w}Title`)).toBe("string");
    }
    for (const s of ["draft", "approved", "paid", "cancelled"]) expect(typeof get(messages, `hr.payroll.status.${s}`)).toBe("string");
    for (const k of ["regular", "correction"]) expect(typeof get(messages, `hr.payroll.kindName.${k}`)).toBe("string");
    for (const k of ["bonus", "penalty", "end_of_service", "other"]) {
      expect(typeof get(messages, `hr.run.kind.${k}`)).toBe("string");
      expect(typeof get(messages, `share.payslip.adjKind.${k}`)).toBe("string");
    }
    for (const k of ["basic", "absence", "late", "overtime", "allowances", "deductions", "adjustments", "advances"]) expect(typeof get(messages, `share.payslip.row.${k}`)).toBe("string");
    for (const k of ["allowance", "deduction", "employer_contribution"]) {
      expect(typeof get(messages, `hr.pay.kindName.${k}`)).toBe("string");
      expect(typeof get(messages, `hr.settings.kindName.${k}`)).toBe("string");
    }
    for (const p of ["hr_view", "hr_employees_manage", "hr_attendance_manage", "hr_advances_manage", "hr_payroll_view", "hr_payroll_prepare", "hr_payroll_post"]) {
      expect(typeof get(messages, `hr.errors.permission.${p}`)).toBe("string");
    }
    for (const t of ["payroll", "advances", "attendance", "leave"]) {
      expect(typeof get(messages, `hr.reports.tab.${t}`)).toBe("string");
      expect(typeof get(messages, `hr.reports.file.${t}`)).toBe("string");
    }
    for (const c of ["branch", "month", "employee", "employees", "basic", "absence", "late", "overtime", "allowances", "deductions", "adjustments", "advances", "net", "paid",
      "outstanding", "employer_contributions", "number", "date", "status", "amount", "deducted", "remaining", "days", "present_days", "absent_days", "leave_days",
      "late_days", "late_minutes", "overtime_hours", "type", "entitled", "used", "available"]) expect(typeof get(messages, `hr.reports.col.${c}`)).toBe("string");
    for (const k of ["employees", "attendance"]) for (const g of ["title", "intro", "fileName", "apply", "done", "toList"]) expect(typeof get(messages, `hr.import.${g}.${k}`)).toBe("string");
    expect(typeof get(messages, "nav.hr")).toBe("string");
    expect(typeof get(messages, "expense.payrollHint")).toBe("string");
  });
});
