import { describe, expect, it } from "vitest";
import { dayText, hrRows, hrTemplate, keyOfHrHeader } from "../hr-import-model";

describe("HR import files (carry 8)", () => {
  it("maps Arabic, English or key headers", () => {
    expect(keyOfHrHeader("employees", "الاسم")).toBe("full_name");
    expect(keyOfHrHeader("employees", "Hired on")).toBe("hired_on");
    expect(keyOfHrHeader("attendance", "رقم الموظف")).toBe("employee_code");
    expect(keyOfHrHeader("attendance", "colour")).toBeNull();
  });
  it("reads an attendance sheet: days and statuses as the RPC takes them, Arabic digits normalised", () => {
    const r = hrRows("attendance", [["رقم الموظف", "اليوم", "الحالة", "دقائق التأخير"], ["E00001", "١٤/١٢/٢٠٢٦", "غائب", ""], [], ["E00002", "2026-12-14", "حاضر", "٢٠"]]);
    expect(r.problems).toEqual([]);
    expect(r.rows).toEqual([{ employee_code: "E00001", day: "2026-12-14", status: "absent" }, { employee_code: "E00002", day: "2026-12-14", status: "present", late_minutes: "20" }]);
    expect(r.lines).toEqual([2, 4]);
  });
  it("leaves a day it cannot read as typed (the server refuses it on its row)", () => {
    expect(dayText("yesterday")).toBe("yesterday");
    expect(dayText("1/2/2026")).toBe("2026-02-01");
  });
  it("names the missing required columns and refuses more rows than the RPC takes", () => {
    expect(hrRows("employees", [["الهاتف"], ["0912"]]).problems).toEqual([{ code: "missing_column", column: "full_name" }, { code: "missing_column", column: "hired_on" }]);
    const big = [["employee_code", "day", "status"], ...Array.from({ length: 3001 }, () => ["E1", "2026-12-01", "absent"])];
    expect(hrRows("attendance", big).problems).toEqual([{ code: "too_many_rows", max: 3000 }]);
  });
  it("writes a template Excel opens in Arabic (BOM, headers, samples)", () => {
    const csv = hrTemplate("employees", "ar");
    expect(csv.startsWith("\uFEFFالاسم,")).toBe(true);
    expect(csv.split("\r\n").length).toBe(4);
  });
});
