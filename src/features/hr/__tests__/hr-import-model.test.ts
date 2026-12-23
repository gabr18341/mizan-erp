import { describe, expect, it } from "vitest";
import { dayText, expiredIdentities, hrRows, hrTemplate, keyOfHrHeader } from "../hr-import-model";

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
  it("maps the identity columns (M4) and keeps their cells as typed (the server reads the words and the dates)", () => {
    expect(keyOfHrHeader("employees", "رقم الوثيقة")).toBe("id_number");
    expect(keyOfHrHeader("employees", "Social insurance number")).toBe("social_insurance_no");
    const r = hrRows("employees", [["الاسم", "تاريخ التعيين", "نوع الوثيقة", "رقم الوثيقة", "تاريخ الميلاد", "الجنس"], ["أحمد", "2024-01-01", "جواز سفر", "p ٠١٢", "١٤/٠٥/١٩٩٠", "ذكر"]]);
    expect(r.problems).toEqual([]);
    expect(r.rows).toEqual([{ full_name: "أحمد", hired_on: "2024-01-01", id_type: "جواز سفر", id_number: "p ٠١٢", date_of_birth: "١٤/٠٥/١٩٩٠", gender: "ذكر" }]);
  });
  it("writes a template whose sample rows fill every column (identity and, T009, contact data included)", () => {
    const lines = hrTemplate("employees", "en").replace("\uFEFF", "").split("\r\n").filter(Boolean);
    const width = lines[0].split(",").length;
    expect(width).toBe(23);
    expect(lines.slice(1).every((l) => l.split(",").length === width)).toBe(true);
  });
  it("writes a template Excel opens in Arabic (BOM, headers, samples)", () => {
    const csv = hrTemplate("employees", "ar");
    expect(csv.startsWith("\uFEFFالاسم,")).toBe(true);
    expect(csv.split("\r\n").length).toBe(4);
  });
});

describe("the employees import's ID_EXPIRED warnings (M4; UPPER_SNAKE like every warning code)", () => {
  it("reads each expired document's row and day, in row order", () => {
    expect(expiredIdentities([
      { code: "ID_EXPIRED", row: 4, id_expiry: "2020-12-31" }, { code: "ID_EXPIRED", row: 1, id_expiry: "2021-02-01" },
    ])).toEqual([{ row: 1, idExpiry: "2021-02-01" }, { row: 4, idExpiry: "2020-12-31" }]);
  });
  it("ignores other warnings and anything malformed", () => {
    expect(expiredIdentities([{ code: "OTHER", row: 1 }, { code: "ID_EXPIRED", row: "2", id_expiry: "2021-01-01" }, { code: "ID_EXPIRED", row: 3, id_expiry: 5 },
      null, "ID_EXPIRED", { code: "ID_EXPIRED", row: 0, id_expiry: "2021-01-01" }])).toEqual([]);
    expect(expiredIdentities(undefined)).toEqual([]);
    expect(expiredIdentities({ code: "ID_EXPIRED" })).toEqual([]);
    // the pre-release lowercase code (before the final fix round) is not a code the server answers any more
    expect(expiredIdentities([{ code: "id_expired", row: 1, id_expiry: "2021-01-01" }])).toEqual([]);
  });
});
