import { createTranslator } from "next-intl";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import ar from "@/i18n/ar.json";
import en from "@/i18n/en.json";
import { driveForm } from "@/lib/__tests__/form-driver";
import { fail, ok } from "@/lib/actions/result";
import { DOCUMENT_FILE_MAX_BYTES, documentFileName, fileSizeText, sniffDocumentFile } from "@/lib/inventory/document-file";
import type { DocumentAttachment } from "@/types/attachments";

// T009 C (20270123000023): the files of a sales invoice, a quote and a purchase invoice, on the app's side.
const act3 = vi.hoisted(() => ({ sendAttachment: vi.fn(), attachmentLink: vi.fn(), attachmentList: vi.fn(), removeAttachment: vi.fn() }));
const refresh = vi.hoisted(() => vi.fn());
const shrinkTo = vi.hoisted(() => vi.fn());
vi.mock("../requests", () => act3);
vi.mock("next-intl", async (real) => {
  const intl = await real<typeof import("next-intl")>();
  return { ...intl, useTranslations: (ns: string) => intl.createTranslator({ locale: "ar", messages: ar, namespace: ns as never }) };
});
vi.mock("next/navigation", () => ({ useRouter: () => ({ refresh }) }));
vi.mock("@/features/inventory/components/shrink-image", () => ({ shrinkTo }));
vi.mock("../repository", () => ({ attachmentsRepo: {} }));
import { AttachmentsPanel } from "../components/AttachmentsPanel";
import { attachmentError, attachmentRights } from "../components/attachments-model";
import { DocumentAttachments } from "../components/DocumentAttachments";
import { makeAttachmentsService } from "../service";
import type { AttachmentsRepo } from "../repository";

const C = "0b0e7a10-0000-4000-8000-000000000001", D = "0b0e7a10-0000-4000-8000-000000000002", F = "0b0e7a10-0000-4000-8000-000000000003";
const PDF = new TextEncoder().encode("%PDF-1.7\n"), WEBP = new TextEncoder().encode("RIFF\0\0\0\0WEBPVP8 ");

describe("what a file is", () => {
  it("by its first bytes: three kinds of picture and PDF, and nothing that carries a script", () => {
    expect(sniffDocumentFile(PDF)).toBe("application/pdf");
    expect(sniffDocumentFile(WEBP)).toBe("image/webp");
    for (const bad of ["<svg xmlns='x'><script/></svg>", "<!doctype html>", "%PD", "PK\u0003\u0004", ""]) expect(sniffDocumentFile(new TextEncoder().encode(bad))).toBeNull();
  });
  it("its name: one line, no character that turns it around, the ending of what is stored, at most 200", () => {
    expect(documentFileName(" فاتورة  المورد.JPG ", "image/webp")).toBe("فاتورة المورد.webp");
    expect(documentFileName("a\u202efdp.exe", "application/pdf")).toBe("a fdp.pdf");
    expect(documentFileName("", "image/png")).toBe("file.png");
    expect(documentFileName(".pdf", "application/pdf")).toBe("file.pdf");
    expect(documentFileName("x".repeat(300), "application/pdf").length).toBeLessThanOrEqual(200);
  });
  it("its size in words", () => expect([10, 300_000, 1_500_000, DOCUMENT_FILE_MAX_BYTES].map(fileSizeText)).toEqual(["1 KB", "293 KB", "1.4 MB", "2.0 MB"]));
});

describe("adding: the file, then its row", () => {
  const repo = () => ({ upload: vi.fn(async () => ok(null)), add: vi.fn(async () => ok(null)) });
  const input = (bytes: Uint8Array, name = "صورة.jpg") => ({ companyId: C, docType: "purchase_invoice" as const, docId: D, fileId: F, name, file: new File([bytes as BlobPart], "file") });
  const service = (r: object) => makeAttachmentsService(r as AttachmentsRepo);
  it("the path is the document's, ends with what the file is, and holds the file's own id, so a repeat finds the same", async () => {
    const r = repo();
    expect((await service(r).add(input(WEBP))).ok).toBe(true);
    const path = `${C}/purchase_invoice/${D}/${F}.webp`;
    expect(r.upload).toHaveBeenCalledWith(path, expect.any(File), "image/webp");
    expect(r.add).toHaveBeenCalledWith({ companyId: C, docType: "purchase_invoice", docId: D, path, name: "صورة.webp" });
  });
  it("another kind, or over 2 MB: refused before anything is sent to storage", async () => {
    const r = repo();
    expect(await service(r).add(input(new TextEncoder().encode("<svg/>"), "a.pdf"))).toMatchObject({ detail: { errors: [{ field: "file", code: "type" }] } });
    const big = new Uint8Array(DOCUMENT_FILE_MAX_BYTES + 1); big.set(PDF);
    expect(await service(r).add(input(big))).toMatchObject({ detail: { errors: [{ field: "file", code: "size" }] } });
    expect(r.upload).not.toHaveBeenCalled();
  });
  it("a file that did not arrive has no row; a row that failed is said, whatever happened to the file", async () => {
    const r = repo();
    r.upload.mockResolvedValueOnce(fail("INSUFFICIENT_PERMISSION") as never);
    expect((await service(r).add(input(PDF))).ok).toBe(false);
    expect(r.add).not.toHaveBeenCalled();
    r.add.mockResolvedValueOnce(fail("UNKNOWN") as never);
    expect((await service(r).add(input(PDF))).ok).toBe(false);
  });
});

describe("who sees which button, as the RPCs judge", () => {
  const w = { write: true, cancel: false }, c = { write: true, cancel: true }, none = { write: false, cancel: false };
  it.each([
    ["his own draft", "sales", "draft", true, w, true, true], ["another's draft", "sales", "draft", false, w, false, false], ["another's draft, may cancel", "purchase", "draft", false, c, true, true],
    ["a posted one", "purchase", "posted", true, w, true, false], ["a posted one, may cancel", "sales", "posted", false, c, true, true], ["a cancelled one", "sales", "cancelled", true, c, false, false],
    ["a quote not answered, another's", "quote", "sent", false, w, true, true], ["a converted quote", "quote", "converted", false, w, true, false], ["a reader", "sales", "posted", false, none, false, false],
  ] as const)("%s", (_, type, status, mine, can, add, remove) => expect(attachmentRights({ type, status, mine }, can)).toEqual({ add, remove }));
  it("every refusal of the two RPCs has its words, in both languages; a shared one keeps the shared words", () => {
    for (const [m, l] of [[ar, "ar"], [en, "en"]] as const) {
      const t = createTranslator({ locale: l, messages: m, namespace: "attachments" }) as never, te = createTranslator({ locale: l, messages: m, namespace: "errors" }) as never;
      for (const [field, code] of [["file", "size"], ["file", "type"], ["attachments", "too_many"], ["document_id", "cancelled"], ["path", "not_found"], ["path", "removed"]]) {
        expect(attachmentError(t, te, fail("VALIDATION_FAILED", { errors: [{ field, code }] }))).toBe((m.attachments.error as Record<string, string>)[`${field}_${code}`]);
      }
      expect(attachmentError(t, te, fail("DRAFT_NOT_OWN"))).toBe(m.errors.DRAFT_NOT_OWN);
    }
  });
});

describe("on the page", () => {
  const file = (id: string, over: Partial<DocumentAttachment> = {}): DocumentAttachment => ({ id, fileId: `f${id}`, name: `ملف ${id}.webp`, mime: "image/webp", size: 300_000, at: "2026-12-20T08:00:00Z", by: null, ...over });
  const show = (files: DocumentAttachment[], can = { canAdd: true, canRemove: true }) => {
    const f = driveForm(<AttachmentsPanel companyId={C} docType="sales_invoice" docId={D} files={files} {...can} />);
    const all = () => f.elements();
    const button = (name: string | RegExp) => all().find((e) => {
      const n = e.props["aria-label"] ?? e.props.children;
      return "onClick" in e.props && typeof n === "string" && (typeof name === "string" ? n === name : name.test(n));
    });
    const settled = () => new Promise((r) => setTimeout(r, 20));
    return {
      all, button, chooser: () => all().find((e) => "onFile" in e.props),
      /** everything said in words on the panel */
      said: () => all().flatMap((e) => [e.props.children]).flat(3).filter((c): c is string => typeof c === "string").join(" | "),
      has: (testId: string) => all().filter((e) => e.props["data-testid"] === testId || e.props.testId === testId),
      press: async (name: string | RegExp) => { (button(name)!.props.onClick as () => void)(); await settled(); },
      pick: async (x: File) => { (all().find((e) => "onFile" in e.props)!.props.onFile as (x: File) => void)(x); await settled(); },
    };
  };
  beforeEach(() => {
    vi.clearAllMocks();
    act3.sendAttachment.mockResolvedValue(ok(null)); act3.removeAttachment.mockResolvedValue(ok(null)); act3.attachmentLink.mockResolvedValue(ok({ url: "https://files.test/x" }));
    act3.attachmentList.mockRejectedValue(new TypeError("Failed to fetch"));
    shrinkTo.mockResolvedValue({ image: new Blob([WEBP as BlobPart], { type: "image/webp" }), cutTo: null });
  });

  it("nothing at all for a reader of a document that has none; a sentence when they could not be read", () => {
    const html = (files: DocumentAttachment[] | null, canAdd: boolean) => renderToStaticMarkup(<DocumentAttachments companyId={C} docType="sales_invoice" docId={D} files={files} canAdd={canAdd} canRemove={canAdd} />);
    expect(html([], false)).toBe("");
    expect(html(null, false)).toContain(ar.attachments.loadFailed);
    expect(html([file("1")], false)).toContain("ملف 1.webp"); // its name at once, before the panel is fetched
    expect(html([], true)).toContain("mz-no-print"); // never on paper
  });
  it("a picture is made small first and sent under an id of its own", async () => {
    const p = show([]);
    await p.pick(new File(["photo"], "IMG_1.jpg", { type: "image/jpeg" }));
    expect(shrinkTo).toHaveBeenCalledWith(expect.anything(), 1600, expect.any(Number), DOCUMENT_FILE_MAX_BYTES);
    const sent = act3.sendAttachment.mock.calls[0][0] as { fileId: string };
    expect(sent).toMatchObject({ companyId: C, docType: "sales_invoice", docId: D, name: "IMG_1.jpg" });
    expect(sent.fileId).toMatch(/^[0-9a-f-]{36}$/);
    expect(p.said()).toContain(ar.attachments.added);
    expect(refresh).toHaveBeenCalledTimes(1);
  });
  it("a PDF goes as it is, whatever type the phone gives it; over 2 MB it is not sent; a file that is no picture is said", async () => {
    const p = show([]);
    await p.pick(new File([PDF as BlobPart], "a.pdf", { type: "" }));
    expect(shrinkTo).not.toHaveBeenCalled();
    expect(act3.sendAttachment).toHaveBeenCalledTimes(1);
    const big = new Uint8Array(DOCUMENT_FILE_MAX_BYTES + 1); big.set(PDF);
    await p.pick(new File([big as BlobPart], "b.pdf", { type: "application/pdf" }));
    expect(p.said()).toContain(ar.attachments.error.file_size);
    shrinkTo.mockResolvedValueOnce(null);
    await p.pick(new File(["?"], "c.heic", { type: "image/heic" }));
    expect(p.said()).toContain(ar.attachments.unreadable);
    expect(act3.sendAttachment).toHaveBeenCalledTimes(1);
  });
  it("an answer that was lost: said, and «حاول مرة أخرى» sends the same file under the same id", async () => {
    const p = show([]);
    act3.sendAttachment.mockRejectedValueOnce(new Error("offline"));
    await p.pick(new File(["photo"], "x.png", { type: "image/png" }));
    expect(p.said()).toContain(ar.errors.network);
    const again = p.all().map((e) => e.props.action as { props: { onClick: () => void; children: string } } | undefined).find((a) => a?.props.children === ar.attachments.retry)!;
    again.props.onClick();
    await new Promise((r) => setTimeout(r, 20));
    const ids = act3.sendAttachment.mock.calls.map((c) => (c[0] as { fileId: string }).fileId);
    expect(ids).toHaveLength(2);
    expect(ids[0]).toBe(ids[1]);
    expect(shrinkTo).toHaveBeenCalledTimes(1);
    expect(p.said()).toContain(ar.attachments.added);
  });
  /** the panel with a list that can change: the page's, and what the server answers when it is asked for it */
  const live = (files: DocumentAttachment[]) => {
    const list = [...files], p = show(list);
    act3.attachmentList.mockImplementation(async () => ok(list));
    const retry = () => p.all().flatMap((e) => [e.props.action as { props: { onClick: () => void; children: string; disabled?: boolean } } | undefined]).find((a) => a?.props.children === ar.attachments.retry);
    return { ...p, list, retry, ids: () => act3.sendAttachment.mock.calls.map((c) => (c[0] as { fileId: string }).fileId), again: async () => { retry()!.props.onClick(); await new Promise((x) => setTimeout(x, 20)); } };
  };
  const photo = (bytes = "photo", name = "x.png") => new File([bytes], name, { type: "image/png" });
  it("after a lost answer the list is read again; the file is there after all: nothing to send, and it is said", async () => {
    const p = live([]);
    act3.sendAttachment.mockRejectedValueOnce(new Error("TIMEOUT"));
    act3.attachmentList.mockImplementation(async () => ok([file("9", { fileId: p.ids()[0] })]));
    await p.pick(photo());
    expect(act3.attachmentList).toHaveBeenCalledWith({ companyId: C, docType: "sales_invoice", docId: D });
    expect(refresh).not.toHaveBeenCalled(); // on a dead line Next would leave the page for the browser's own
    expect(p.has("attachment")).toHaveLength(1);
    expect(p.retry()).toBeUndefined();
    expect(p.said()).toContain(ar.attachments.added);
    expect(p.said()).not.toContain(ar.errors.network);
    await p.pick(photo("photo", "again.png")); // the same file once more: it is there
    expect(act3.sendAttachment).toHaveBeenCalledTimes(1);
    expect(p.said()).toContain(ar.attachments.added);
  });
  const confirmRemoval = async (p: ReturnType<typeof live>, name: string) => {
    await p.press(name);
    const ask = p.all().find((e) => e.props.children === ar.attachments.removeQuestion)!.props.action as { props: { children: { props: { onClick: () => void } }[] } };
    ask.props.children[0].props.onClick();
    await new Promise((x) => setTimeout(x, 20));
  };
  it("no line at all: the page is never read again, the files, the message and «try again» stay, for adding and for removing", async () => {
    const p = live([file("1")]);
    const dead = new TypeError("Failed to fetch");
    act3.attachmentList.mockRejectedValue(dead);
    act3.sendAttachment.mockRejectedValueOnce(dead);
    await p.pick(photo());
    act3.removeAttachment.mockRejectedValueOnce(dead);
    await confirmRemoval(p, "أزل ملف 1.webp");
    expect(refresh).not.toHaveBeenCalled();
    expect(p.has("attachment")).toHaveLength(1);
    expect(p.has("attachment-error")).toHaveLength(2);
    await p.again();
    expect(p.ids()[1]).toBe(p.ids()[0]);
    expect(refresh).toHaveBeenCalledTimes(1); // the server has answered
  });
  it("a removal whose answer was lost: the row is gone from the list, so it is said to be removed; still there, the network is said", async () => {
    const p = live([file("1"), file("2")]);
    act3.removeAttachment.mockRejectedValue(new Error("TIMEOUT"));
    await confirmRemoval(p, "أزل ملف 1.webp");
    expect(p.said()).toContain(ar.errors.network);
    act3.attachmentList.mockImplementation(async () => ok([file("2")]));
    await confirmRemoval(p, "أزل ملف 1.webp");
    expect(p.said()).not.toContain(ar.errors.network);
    expect(p.said()).toContain(ar.attachments.removed);
    expect(p.has("attachment")).toHaveLength(1);
  });
  it("the same file chosen again after a lost answer goes under its first id; another file under its own, and the first keeps its «try again»", async () => {
    const p = live([]);
    act3.sendAttachment.mockRejectedValueOnce(new Error("TIMEOUT"));
    await p.pick(photo());
    await p.pick(photo("other", "y.png"));
    expect(p.retry()).toBeDefined();
    await p.pick(photo("photo", "renamed.png"));
    const [first, other, same] = p.ids();
    expect(same).toBe(first);
    expect(other).not.toBe(first);
    expect(p.retry()).toBeUndefined();
  });
  it("«view» and «remove» on another file leave the message and its «try again»", async () => {
    const p = live([file("1"), file("2")]);
    act3.sendAttachment.mockRejectedValueOnce(new Error("TIMEOUT"));
    await p.pick(photo());
    await p.press("اعرض ملف 1.webp");
    await p.press("أزل ملف 2.webp");
    expect(p.said()).toContain(ar.errors.network);
    await p.again();
    expect(p.ids()[1]).toBe(p.ids()[0]);
  });
  it("a file removed and chosen again is another file", async () => {
    const p = live([]);
    act3.sendAttachment.mockRejectedValueOnce(new Error("TIMEOUT"));
    await p.pick(photo());
    p.list.push(file("9", { fileId: p.ids()[0] }));
    await p.press("أزل ملف 9.webp");
    const ask = p.all().find((e) => e.props.children === ar.attachments.removeQuestion)!.props.action as { props: { children: { props: { onClick: () => void; children: string } }[] } };
    ask.props.children[0].props.onClick();
    await new Promise((x) => setTimeout(x, 20));
    p.list.pop();
    await p.pick(photo());
    expect(p.ids()[1]).not.toBe(p.ids()[0]);
  });
  it("while a file is on its way: another opens at once, nothing is removed, and «added» stands beside the chooser", async () => {
    const p = live([file("1")]);
    let arrive: (r: unknown) => void = () => {};
    act3.sendAttachment.mockReturnValueOnce(new Promise((x) => { arrive = x; }));
    await p.pick(photo());
    expect(p.chooser()!.props.disabled).toBe(true);
    expect(p.button("أزل ملف 1.webp")!.props.disabled).toBe(true);
    await p.press("اعرض ملف 1.webp");
    expect(p.has("attachment-image")).toHaveLength(1);
    arrive(ok(null));
    await new Promise((x) => setTimeout(x, 20));
    const order = p.all().map((e) => ("onFile" in e.props ? "chooser" : e.props.tone === "success" ? "added" : e.props["data-testid"] === "attachment" ? "file" : null)).filter(Boolean);
    expect(order).toEqual(["file", "added", "chooser"]);
  });
  it("a picture that small cannot be read is said before it is added; added only when asked", async () => {
    const p = live([]);
    shrinkTo.mockResolvedValue({ image: new Blob([WEBP as BlobPart], { type: "image/webp" }), cutTo: 144 });
    await p.pick(photo());
    expect(act3.sendAttachment).not.toHaveBeenCalled();
    const ask = () => p.all().find((e) => e.props.children === ar.attachments.unclear)!.props.action as { props: { children: { props: { onClick: () => void } }[] } };
    ask().props.children[1].props.onClick();
    expect(p.said()).not.toContain(ar.attachments.unclear);
    await p.pick(photo());
    ask().props.children[0].props.onClick();
    await new Promise((x) => setTimeout(x, 20));
    expect(act3.sendAttachment).toHaveBeenCalledTimes(1);
    shrinkTo.mockResolvedValue({ image: new Blob([WEBP as BlobPart], { type: "image/webp" }), cutTo: 600 });
    await p.pick(photo("wide"));
    expect(act3.sendAttachment).toHaveBeenCalledTimes(2);
  });
  it("a refusal is said in its words, with nothing to repeat", async () => {
    const p = show([]);
    act3.sendAttachment.mockResolvedValueOnce(fail("VALIDATION_FAILED", { errors: [{ field: "attachments", code: "too_many" }] }));
    await p.pick(new File(["photo"], "x.png", { type: "image/png" }));
    expect(p.has("attachment-error")[0].props.children).toBe(ar.attachments.error.attachments_too_many);
    expect(p.all().some((e) => e.props.tone === "error" && e.props.action)).toBe(false);
  });
  it("five: the chooser goes, and why", () => {
    const p = show(["1", "2", "3", "4", "5"].map((i) => file(i)));
    expect(p.chooser()).toBeUndefined();
    expect(p.said()).toContain("بلغ المستند 5 ملفات");
    expect(p.has("attachment")).toHaveLength(5);
  });
  it("a picture opens under its line and closes; a PDF opens in the window of the press, which closes when there is no file", async () => {
    const p = show([file("1"), file("2", { mime: "application/pdf" })]);
    await p.press("اعرض ملف 1.webp");
    expect(p.has("attachment-image")[0].props.src).toBe("https://files.test/x");
    await p.press("أخفِ ملف 1.webp");
    expect(p.has("attachment-image")).toHaveLength(0);
    const win = { opener: {} as unknown, closed: false, location: { href: "" }, close: vi.fn() };
    vi.stubGlobal("window", { open: () => win });
    await p.press("اعرض ملف 2.webp");
    expect(win.location.href).toBe("https://files.test/x");
    expect(win.opener).toBeNull();
    act3.attachmentLink.mockResolvedValueOnce(fail("NOT_FOUND"));
    await p.press("اعرض ملف 2.webp");
    expect(win.close).toHaveBeenCalled();
    expect(p.said()).toContain(ar.attachments.gone);
    vi.unstubAllGlobals();
  });
  it("a file that will not open says so under its own line; what was added is said beside the chooser, below the list", async () => {
    const p = show([file("1"), file("2")]);
    const order = (testId: string) => p.all().map((e) => e.props["data-testid"] ?? ("onFile" in e.props ? "chooser" : e.props.tone === "success" ? "done" : null)).filter((x) => x === testId || x === "attachment" || x === "chooser");
    act3.attachmentLink.mockResolvedValueOnce(fail("NOT_FOUND"));
    await p.press("اعرض ملف 1.webp");
    expect(order("attachment-error")).toEqual(["attachment", "attachment-error", "attachment", "chooser"]);
    await p.pick(new File(["photo"], "x.png", { type: "image/png" }));
    expect(order("done")).toEqual(["attachment", "attachment", "done", "chooser"]);
  });
  it("full, for who may not remove: the limit, and no advice they cannot follow", () => {
    const p = show(["1", "2", "3", "4", "5"].map((i) => file(i)), { canAdd: true, canRemove: false });
    expect(p.said()).toContain("بلغ المستند 5 ملفات");
    expect(p.said()).not.toContain("أزل ملفاً");
  });
  it("removing asks first; who may not remove has no button, and still opens", async () => {
    const p = show([file("1")]);
    await p.press("أزل ملف 1.webp");
    expect(act3.removeAttachment).not.toHaveBeenCalled();
    const ask = p.all().find((e) => e.props.children === ar.attachments.removeQuestion)!.props.action as { props: { children: { props: { onClick: () => void; children: string } }[] } };
    ask.props.children.find((b) => b.props.children === ar.attachments.removeConfirm)!.props.onClick();
    await new Promise((r) => setTimeout(r, 20));
    expect(act3.removeAttachment).toHaveBeenCalledWith({ companyId: C, id: "1" });
    expect(p.said()).toContain(ar.attachments.removed);
    const reader = show([file("1")], { canAdd: false, canRemove: false });
    expect(reader.button(/^أزل/)).toBeUndefined();
    expect(reader.chooser()).toBeUndefined();
    expect(reader.button("اعرض ملف 1.webp")).toBeDefined();
  });
});
