import { beforeEach, describe, expect, it, vi } from "vitest";
import { driveForm } from "@/lib/__tests__/form-driver";

// T009 review, round 2: a date on the page that cannot be read, on the attendance page and behind the «end service» dialog.
const act = vi.hoisted(() => ({ save: vi.fn(), attendance: vi.fn(), unread: [] as object[] }));
vi.mock("next-intl", () => ({ useTranslations: () => Object.assign((k: string) => k, { has: () => true, raw: (k: string) => k }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh() {}, push() {}, replace() {} }), useSearchParams: () => new URLSearchParams() }));
vi.mock("../actions", () => ({ saveEmployeeAction: act.save, recordAttendanceAction: act.attendance }));
vi.stubGlobal("window", { location: { search: "" }, addEventListener() {}, removeEventListener() {} });
vi.stubGlobal("document", { querySelector: () => null, querySelectorAll: () => act.unread });
import { AttendanceToday } from "../components/AttendanceToday";
import { EmployeeForm } from "../components/EmployeeForm";

const field = () => ({ getClientRects: () => [1], dispatchEvent: vi.fn(), focus: vi.fn() });
const settled = () => new Promise((r) => setTimeout(r));
beforeEach(() => { vi.clearAllMocks(); act.unread = []; act.save.mockResolvedValue(undefined); act.attendance.mockResolvedValue(undefined); });

describe("ending a service while the hire date cannot be read", () => {
  const form = () => {
    const f = driveForm(<EmployeeForm contact={null} companyId="c" employee={{ id: "e", code: "1", name: "e", fullName: "سارة", hiredOn: "2026-01-01", endedOn: null, phone: null, branchId: "b", departmentId: null, jobTitle: null, memberId: null, payMethod: "cash", bankAccount: null, notes: null } as never}
      branches={[{ value: "b", label: "b" }]} departments={[]} members={[]} defaultBranchId="b" today="2026-12-22" canManage />);
    const dialog = () => f.elements().find((e) => "onConfirm" in e.props)!.props as { onConfirm: () => void; onClose: () => void };
    const says = () => f.elements().some((e) => e.props.children === "endNoHire");
    return { f, dialog, says };
  };
  it("the dialog says so and nothing is saved; corrected, it ends", async () => {
    const { f, dialog, says } = form();
    f.change("hiredOn", "", "value"); // what the field hands over for 31/11/2026
    dialog().onConfirm();
    await settled();
    expect(says()).toBe(true);
    expect(act.save).not.toHaveBeenCalled();
    dialog().onClose();
    expect(says()).toBe(false);
    f.change("hiredOn", "2026-01-02", "value");
    dialog().onConfirm();
    await settled();
    expect(says()).toBe(false);
    expect(act.save).toHaveBeenCalledTimes(1);
  });
});

describe("the attendance of a day that cannot be read", () => {
  it("is not saved to the last good day: it stops at the field", async () => {
    const f = driveForm(<AttendanceToday companyId="c" day="2026-12-20" today="2026-12-22" people={[{ id: "p", code: "1", name: "p" }] as never} stored={[]} leaveTypes={[]} importHref={null} reportHref={null} />);
    const row = () => f.elements().find((e) => "rows" in e.props)!.props.rows as { choices: { value: string; onPress: () => void }[] }[];
    row()[0].choices.find((c) => c.value === "absent")!.onPress();
    const save = async () => { (f.elements().find((e) => e.props["data-testid"] === "attendance-save")!.props.onClick as () => void)(); await settled(); };
    const day = field();
    act.unread = [day];
    await save();
    expect(act.attendance).not.toHaveBeenCalled();
    expect(day.focus).toHaveBeenCalled();
    act.unread = [];
    await save();
    expect(act.attendance).toHaveBeenCalledTimes(1);
  });
});
