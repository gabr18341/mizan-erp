import { beforeEach, describe, expect, it, vi } from "vitest";

const act = vi.hoisted(() => ({ save: vi.fn(), validate: vi.fn(), table: [] as string[][] }));
vi.mock("next-intl", () => ({ useTranslations: (ns?: string) => Object.assign((k: string, v?: Record<string, unknown>) => `${ns}.${k}${v ? ` ${Object.values(v).join(" ")}` : ""}`, { has: () => true, raw: (k: string) => k }), useLocale: () => "ar" }));
vi.mock("next/navigation", () => ({ useSearchParams: () => new URLSearchParams(), useRouter: () => ({ refresh: vi.fn(), push: vi.fn(), replace: vi.fn() }) }));
vi.mock("@/features/sales/actions", () => ({ saveCustomerAction: act.save, deactivateCustomerAction: vi.fn() }));
vi.mock("@/features/purchases/actions", () => ({ validatePartyImportAction: act.validate, applyPartyImportAction: vi.fn() }));
vi.mock("@/features/inventory/components/import-file", () => ({ checkImportFile: () => null }));
vi.mock("@/features/inventory/components/import-parser", () => ({ readImportFile: async () => act.table }));

import { PartyImport } from "@/features/purchases/components/PartyImport";
import { driveForm } from "@/lib/__tests__/form-driver";
import { CustomerForm } from "../components/CustomerForm";
import { PhoneHint } from "../components/PhoneHint";

const T = "sales.customers", FIELDS = ["phone", "phone2", "whatsapp"] as const;
const form = () => driveForm(<CustomerForm companyId="c" customer={null} branches={[]} priceLists={[]} canManage memberAllBranches back={null} focus={null} />);
type Form = ReturnType<typeof form>;
const field = (f: Form, name: string) => f.elements().find((e) => e.props.label === `${T}.${name}` && "onBlur" in e.props)!.props as { error?: string; hint?: string; onBlur: () => void };
beforeEach(() => vi.clearAllMocks());

describe("a customer's three numbers in his form (T009)", () => {
  it.each(FIELDS)("%s: how it will be saved, while typing; that it is no number, on leaving the field; gone once it is typed in again", (name) => {
    const f = form();
    f.change(`${T}.${name}`, "0912 345 678");
    expect(field(f, name)).toMatchObject({ hint: `${T}.phoneSaved +249912345678`, error: undefined });
    f.change(`${T}.${name}`, "12345");
    expect(field(f, name).error, "not while it is being typed").toBeUndefined();
    field(f, name).onBlur();
    expect(field(f, name).error).toBe(`${T}.errors.field.${name}`);
    for (const other of FIELDS.filter((x) => x !== name)) expect(field(f, other).error).toBeUndefined();
    f.change(`${T}.${name}`, "0912345678");
    expect(field(f, name).error).toBeUndefined();
    field(f, name).onBlur();
    expect(field(f, name).error).toBeUndefined();
  });
  it("one that is no number is not sent, and the error stands on its own field", async () => {
    const f = form();
    f.change(`${T}.name`, "علي");
    f.change(`${T}.whatsapp`, "12345");
    await f.submit();
    expect(act.save).not.toHaveBeenCalled();
    expect(field(f, "whatsapp").error).toBe(`${T}.errors.field.whatsapp`);
    expect(field(f, "phone").error).toBeUndefined();
  });
});

describe("why a WhatsApp button is off, and the way to fix it", () => {
  const said = (props: Parameters<typeof PhoneHint>[0]) => driveForm(<PhoneHint {...props} />).elements().map((e) => e.props.children).flat().filter((x): x is string => typeof x === "string").join("").replaceAll("sales.share.", " ").trim();
  it("names the number that was refused: the WhatsApp number, or the phone", () => {
    expect(said({ state: "invalid", fix: { kind: "edit", href: "/x", field: "whatsapp" } })).toBe("badWhatsapp fixWhatsapp");
    expect(said({ state: "invalid", fix: { kind: "edit", href: "/x" } })).toBe("badPhone fixPhone");
    expect(said({ state: "invalid", fix: { kind: "none", field: "whatsapp" } })).toBe("badWhatsapp  phoneWho");
    expect(said({ state: "missing", fix: { kind: "edit", href: "/x" } })).toBe("noPhone addPhone");
  });
});

describe("the import preview", () => {
  it("says which rows have a number WhatsApp cannot reach, on the row, and lets the file in; a row with an error shows its error only", async () => {
    act.table = [["name", "phone", "whatsapp"], ["أ", "0912345678", ""], ["ب", "0912345678", "0212345678"], ["ج", "12345", ""]];
    const open = async (answer: object) => {
      act.validate.mockResolvedValue({ ok: true, data: { valid: true, errors: [], rows: 3, openings: 0, warnings: [], ...answer } });
      const f = driveForm(<PartyImport companyId="c" kind="customers" listHref="/l" />);
      (f.elements().find((e) => "onFile" in e.props)!.props.onFile as (x: unknown) => void)({ name: "a.csv" });
      await new Promise((r) => setTimeout(r, 5));
      const els = f.elements(), all = els.map((e) => e.props.children).flat().filter((x): x is string => typeof x === "string");
      return { rows: all.filter((x) => x.includes("unsendableNumber")), count: els.find((e) => e.props["data-testid"] === "import-unsendable")?.props.children,
        blocked: els.find((e) => e.props.children === "purchases.import.apply.customers")!.props.disabled };
    };
    expect(await open({})).toEqual({ rows: ["رقم واتساب: purchases.import.unsendableNumber", "الهاتف: purchases.import.unsendableNumber"], count: "purchases.import.unsendable 2", blocked: false });
    expect(await open({ valid: false, errors: [{ row: 3, field: "name", code: "duplicate" }] })).toEqual({ rows: ["رقم واتساب: purchases.import.unsendableNumber"], count: "purchases.import.unsendable 1", blocked: true });
  });
});
