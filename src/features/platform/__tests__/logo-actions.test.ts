import { beforeEach, describe, expect, it, vi } from "vitest";
import { ok } from "@/lib/actions/result";

// T004 follow-ups Task 6: the logo actions (zod, session, one service call), the repository's storage calls (upsert:false, the object's name,
// the member's session client) and the till's download transport.
const storage = vi.hoisted(() => ({ upload: vi.fn(), download: vi.fn(), createSignedUrl: vi.fn(), from: vi.fn() }));
const db = vi.hoisted(() => ({ getClaims: vi.fn(), rpc: vi.fn(), select: vi.fn() }));
vi.mock("@/lib/supabase/server", () => ({
  createServerClient: async () => ({
    auth: { getClaims: db.getClaims },
    rpc: db.rpc,
    storage: { from: storage.from },
    from: () => ({ select: () => ({ eq: () => ({ maybeSingle: db.select }) }) }),
  }),
}));
vi.mock("@/lib/supabase/anon", () => ({ createAnonClient: () => ({}) }));
vi.mock("next/headers", () => ({ cookies: async () => ({ delete: vi.fn() }) }));
vi.mock("next/navigation", () => ({ redirect: vi.fn() }));

import { companyLogoAction, removeCompanyLogoAction, uploadCompanyLogoAction } from "../actions";
import { platformRepo } from "../repository";
import { logoUploadFailure } from "../logo";
import { tillLogo } from "@/features/pos/components/till-transport";

const C = "00000000-0000-4000-8000-000000000001";
const PATH = new RegExp(`^${C}/logo/[0-9a-f-]{36}\\.png$`);
const png = (size = 100) => new File([new Uint8Array(size)], "logo.png", { type: "image/png" });
const form = (f: File | null) => { const fd = new FormData(); if (f) fd.set("file", f); return fd; };

beforeEach(() => {
  vi.resetAllMocks();
  storage.from.mockReturnValue({ upload: storage.upload, download: storage.download, createSignedUrl: storage.createSignedUrl });
  db.getClaims.mockResolvedValue({ data: { claims: { sub: "u1" } }, error: null });
});

describe("uploadCompanyLogoAction", () => {
  it("uploads a new <company>/logo/<uuid>.png with upsert:false, then points logo_path at it", async () => {
    storage.upload.mockResolvedValue({ data: { path: "x" }, error: null });
    db.rpc.mockResolvedValue({ data: { settings: {} }, error: null, status: 200 });
    const res = await uploadCompanyLogoAction(C, form(png()));
    expect(res.ok).toBe(true);
    const path = (res as { data: { path: string } }).data.path;
    expect(path).toMatch(PATH);
    expect(storage.from).toHaveBeenCalledWith("company-logos");
    expect(storage.upload).toHaveBeenCalledWith(path, expect.any(File), { contentType: "image/png", upsert: false });
    expect(db.rpc).toHaveBeenCalledWith("company_update_settings", { p_company_id: C, p_settings: { logo_path: path } });
  });

  it("each upload gets a new name (append-only bucket)", async () => {
    storage.upload.mockResolvedValue({ data: {}, error: null });
    db.rpc.mockResolvedValue({ data: {}, error: null, status: 200 });
    const a = await uploadCompanyLogoAction(C, form(png()));
    const b = await uploadCompanyLogoAction(C, form(png()));
    expect(a.ok && b.ok && a.data.path !== b.data.path).toBe(true);
  });

  it("refuses an SVG, an oversized file and a missing file before touching storage or the session", async () => {
    for (const f of [new File(["<svg/>"], "x.svg", { type: "image/svg+xml" }), png(200_001), null]) {
      expect(await uploadCompanyLogoAction(C, form(f))).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    }
    expect(await uploadCompanyLogoAction("not-a-uuid", form(png()))).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    expect(storage.upload).not.toHaveBeenCalled();
    expect(db.getClaims).not.toHaveBeenCalled();
  });

  it("NOT_AUTHENTICATED without a session", async () => {
    db.getClaims.mockResolvedValue({ data: null, error: null });
    expect(await uploadCompanyLogoAction(C, form(png()))).toEqual({ ok: false, code: "NOT_AUTHENTICATED" });
    expect(storage.upload).not.toHaveBeenCalled();
  });

  it("the storage policy's refusal is INSUFFICIENT_PERMISSION, and nothing is saved", async () => {
    storage.upload.mockResolvedValue({ data: null, error: { message: "new row violates row-level security policy", statusCode: "403" } });
    expect(await uploadCompanyLogoAction(C, form(png()))).toEqual({ ok: false, code: "INSUFFICIENT_PERMISSION" });
    expect(db.rpc).not.toHaveBeenCalled();
  });

  it("the RPC's refusal comes back with its detail (the page names the field)", async () => {
    storage.upload.mockResolvedValue({ data: {}, error: null });
    db.rpc.mockResolvedValue({ data: null, error: { code: "P0001", message: "VALIDATION_FAILED", details: '{"errors":[{"field":"logo_path","code":"invalid"}]}' }, status: 400 });
    expect(await uploadCompanyLogoAction(C, form(png()))).toEqual({ ok: false, code: "VALIDATION_FAILED", detail: { errors: [{ field: "logo_path", code: "invalid" }] } });
  });
});

describe("logoUploadFailure (storage errors -> known action codes, never a raw code)", () => {
  it("maps the bucket's limits and the policy", () => {
    expect(logoUploadFailure({ statusCode: "403", message: "x" })).toEqual({ code: "INSUFFICIENT_PERMISSION" });
    expect(logoUploadFailure({ status: 413, message: "Payload too large" })).toEqual({ code: "VALIDATION_FAILED", detail: { errors: [{ field: "file", code: "size" }] } });
    expect(logoUploadFailure({ statusCode: "400", message: "The object exceeded the maximum allowed size" }).detail?.errors[0].code).toBe("size");
    expect(logoUploadFailure({ statusCode: "415", message: "mime type image/svg+xml is not supported" }).detail?.errors[0].code).toBe("type");
    expect(logoUploadFailure({ statusCode: "500", message: "boom" })).toEqual({ code: "UNKNOWN" });
  });
});

describe("removeCompanyLogoAction", () => {
  it("sends logo_path null", async () => {
    db.rpc.mockResolvedValue({ data: { settings: {} }, error: null, status: 200 });
    expect(await removeCompanyLogoAction(C)).toEqual(ok(null));
    expect(db.rpc).toHaveBeenCalledWith("company_update_settings", { p_company_id: C, p_settings: { logo_path: null } });
  });
  it("a member without settings.manage gets the RPC's refusal", async () => {
    db.rpc.mockResolvedValue({ data: null, error: { code: "P0001", message: "INSUFFICIENT_PERMISSION", details: null }, status: 400 });
    expect(await removeCompanyLogoAction(C)).toEqual({ ok: false, code: "INSUFFICIENT_PERMISSION" });
  });
});

describe("companyLogoAction (the till's download)", () => {
  it("downloads only an object of the company's own logo folder, with the session client", async () => {
    const p = `${C}/logo/11111111-1111-4111-8111-111111111111.png`;
    storage.download.mockResolvedValue({ data: new Blob([new Uint8Array([0x89, 0x50, 0x4e, 0x47])], { type: "image/png" }), error: null });
    expect(await companyLogoAction(C, p)).toEqual(ok({ type: "image/png", base64: "iVBORw==" }));
    expect(storage.download).toHaveBeenCalledWith(p);
    for (const bad of [`${C}/x.png`, `00000000-0000-4000-8000-000000000009/logo/11111111-1111-4111-8111-111111111111.png`, "../etc/passwd"]) {
      expect(await companyLogoAction(C, bad)).toMatchObject({ ok: false, code: "VALIDATION_FAILED" });
    }
    expect(storage.download).toHaveBeenCalledTimes(1);
  });
  it("a refused or missing object is NOT_FOUND", async () => {
    storage.download.mockResolvedValue({ data: null, error: { message: "Object not found", statusCode: "400" } });
    expect(await companyLogoAction(C, `${C}/logo/11111111-1111-4111-8111-111111111111.jpg`)).toEqual({ ok: false, code: "NOT_FOUND" });
  });
});

describe("the settings page's read", () => {
  it("returns the logo path with a 5-minute signed preview link", async () => {
    const p = `${C}/logo/11111111-1111-4111-8111-111111111111.png`;
    db.select.mockResolvedValue({ data: { settings: { receipt: { width: 58 } }, logo_path: p }, error: null });
    storage.createSignedUrl.mockResolvedValue({ data: { signedUrl: "https://x.test/signed" }, error: null });
    expect(await platformRepo.companySettings(C)).toEqual({ whatsappTemplate: null, scaleBarcode: null, receipt: { width: 58 }, invoiceFooter: null, printBankAccounts: null, logo: { path: p, url: "https://x.test/signed" } });
    expect(storage.createSignedUrl).toHaveBeenCalledWith(p, 300);
  });
  it("no logo: null, and nothing is signed", async () => {
    db.select.mockResolvedValue({ data: { settings: {}, logo_path: null }, error: null });
    expect((await platformRepo.companySettings(C)).logo).toBeNull();
    expect(storage.createSignedUrl).not.toHaveBeenCalled();
  });
});

describe("tillLogo (the till's transport for syncLogo)", () => {
  it("turns the action's bytes into a Blob; a refusal throws (syncLogo keeps the last logo)", async () => {
    const action = vi.fn(async () => ok({ type: "image/png", base64: "iVBORw==" }));
    const blob = await tillLogo(C, action)("p");
    expect(action).toHaveBeenCalledWith(C, "p");
    expect(blob.type).toBe("image/png");
    expect([...new Uint8Array(await blob.arrayBuffer())]).toEqual([0x89, 0x50, 0x4e, 0x47]);
    await expect(tillLogo(C, async () => ({ ok: false as const, code: "NOT_FOUND" as const }))("p")).rejects.toThrow("NOT_FOUND");
  });
});

describe("the logo of a printed letterhead", () => {
  const p = `${C}/logo/11111111-1111-4111-8111-111111111111.png`;
  beforeEach(() => { db.select.mockResolvedValue({ data: { name: "شركة", logo_path: p }, error: null }); vi.spyOn(console, "error").mockImplementation(() => {}); });
  it("storage that never answers the signing: the paper has its company after 2.5 s, without a logo", async () => {
    vi.useFakeTimers();
    try {
      storage.createSignedUrl.mockReturnValue(new Promise(() => {}));
      const done = vi.fn();
      const paper = platformRepo.printLetterhead(C).then((v) => { done(); return v; });
      await vi.advanceTimersByTimeAsync(2499);
      expect(done).not.toHaveBeenCalled();
      await vi.advanceTimersByTimeAsync(1);
      expect(done).toHaveBeenCalled();
      expect(await paper).toEqual({ company: { name: "شركة" }, logo: null, branch: null });
      // the logo of a document printed inside the app, which brings its own seller
      const alone = platformRepo.printLogo(C);
      await vi.advanceTimersByTimeAsync(2500);
      expect(await alone).toBeNull();
    } finally { vi.useRealTimers(); }
  });
  it("an answer in time is used, and leaves no timer behind; a refusal or a broken connection prints without", async () => {
    vi.useFakeTimers();
    try {
      storage.createSignedUrl.mockResolvedValue({ data: { signedUrl: "https://x.test/signed" }, error: null });
      expect((await platformRepo.printLetterhead(C)).logo).toBe("https://x.test/signed");
      expect(await platformRepo.printLogo(C)).toBe("https://x.test/signed");
      storage.createSignedUrl.mockResolvedValue({ data: null, error: { message: "no" } });
      expect((await platformRepo.printLetterhead(C)).logo).toBeNull();
      storage.createSignedUrl.mockRejectedValue(new Error("reset"));
      expect((await platformRepo.printLetterhead(C)).logo).toBeNull();
      expect(vi.getTimerCount()).toBe(0);
    } finally { vi.useRealTimers(); }
  });
});
