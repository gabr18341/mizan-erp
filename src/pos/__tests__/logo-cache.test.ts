import "fake-indexeddb/auto";
import { describe, expect, it, vi } from "vitest";
import type { ActionResult } from "@/lib/actions/result";
import { getMeta, setMeta } from "../local-repository";
import { cachedLogo, LOGO_CACHE_MAX_BYTES, syncLogo } from "../logo-cache";
import { createTerminal } from "../terminal";
import { bootstrap, freshDb, IDS } from "./fixtures";

// Review Focus 2: the logo replaced or removed while a till is offline, or its download failing. The receipt keeps the last good logo or
// none, never a broken image, and never a crafted value.
const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 1, 2, 3]);
const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 16, 0x4a, 0x46, 0x49, 0x46]);
const WEBP = new Uint8Array([0x52, 0x49, 0x46, 0x46, 4, 0, 0, 0, 0x57, 0x45, 0x42, 0x50, 0x56, 0x50]);
const P1 = `${IDS.company}/logo/11111111-1111-4111-8111-111111111111.png`;
const P2 = `${IDS.company}/logo/22222222-2222-4222-8222-222222222222.jpg`;

const b64 = (b: Uint8Array) => Buffer.from(b).toString("base64");
/** a fetchBlob that serves the given blob per path and counts its calls */
function fetcher(files: Record<string, Blob | Error>) {
  const calls: string[] = [];
  const fetchBlob = async (path: string) => {
    calls.push(path);
    const f = files[path];
    if (!f) throw new Error("not found");
    if (f instanceof Error) throw f;
    return f;
  };
  return { fetchBlob, calls };
}

describe("syncLogo / cachedLogo", () => {
  it("downloads a new path and keeps it as a data URL typed by its bytes (not by what the server says)", async () => {
    const db = await freshDb();
    const f = fetcher({ [P1]: new Blob([PNG], { type: "application/octet-stream" }) });
    await syncLogo(db, P1, f.fetchBlob);
    expect(f.calls).toEqual([P1]);
    expect(await cachedLogo(db)).toBe(`data:image/png;base64,${b64(PNG)}`);
    expect(await getMeta(db, "logo")).toEqual({ path: P1, dataUrl: `data:image/png;base64,${b64(PNG)}` });
  });

  it("does nothing when the path is unchanged (idempotent: no second download)", async () => {
    const db = await freshDb();
    const f = fetcher({ [P1]: new Blob([PNG]) });
    await syncLogo(db, P1, f.fetchBlob);
    await syncLogo(db, P1, f.fetchBlob);
    await syncLogo(db, P1, f.fetchBlob);
    expect(f.calls).toEqual([P1]);
  });

  it("a changed path triggers a refetch and replaces the logo", async () => {
    const db = await freshDb();
    const f = fetcher({ [P1]: new Blob([PNG]), [P2]: new Blob([JPEG]) });
    await syncLogo(db, P1, f.fetchBlob);
    await syncLogo(db, P2, f.fetchBlob);
    expect(f.calls).toEqual([P1, P2]);
    expect(await cachedLogo(db)).toBe(`data:image/jpeg;base64,${b64(JPEG)}`);
  });

  it("WebP is kept as image/webp", async () => {
    const db = await freshDb();
    await syncLogo(db, P1, fetcher({ [P1]: new Blob([WEBP]) }).fetchBlob);
    expect(await cachedLogo(db)).toBe(`data:image/webp;base64,${b64(WEBP)}`);
  });

  it("null clears the logo (removed in the settings)", async () => {
    const db = await freshDb();
    const f = fetcher({ [P1]: new Blob([PNG]) });
    await syncLogo(db, P1, f.fetchBlob);
    await syncLogo(db, null, f.fetchBlob);
    expect(await cachedLogo(db)).toBeNull();
    expect(await getMeta(db, "logo")).toBeUndefined();
    expect(f.calls).toEqual([P1]);
  });

  it("a failed fetch keeps the previous logo and does not throw", async () => {
    const db = await freshDb();
    const f = fetcher({ [P1]: new Blob([PNG]), [P2]: new Error("offline") });
    await syncLogo(db, P1, f.fetchBlob);
    await expect(syncLogo(db, P2, f.fetchBlob)).resolves.toBeUndefined();
    expect(await cachedLogo(db)).toBe(`data:image/png;base64,${b64(PNG)}`);
    // ... and the next contact tries the new path again (it was not recorded as done)
    await syncLogo(db, P2, fetcher({ [P2]: new Blob([JPEG]) }).fetchBlob);
    expect(await cachedLogo(db)).toBe(`data:image/jpeg;base64,${b64(JPEG)}`);
  });

  it("a download that is not a PNG / JPEG / WebP (an SVG, HTML) or is too large keeps the previous logo", async () => {
    const db = await freshDb();
    await syncLogo(db, P1, fetcher({ [P1]: new Blob([PNG]) }).fetchBlob);
    const svg = new Blob(['<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>'], { type: "image/png" });
    await syncLogo(db, P2, fetcher({ [P2]: svg }).fetchBlob);
    expect(await cachedLogo(db)).toBe(`data:image/png;base64,${b64(PNG)}`);
    const big = new Uint8Array(LOGO_CACHE_MAX_BYTES + 1);
    big.set(PNG);
    await syncLogo(db, P2, fetcher({ [P2]: new Blob([big]) }).fetchBlob);
    expect(await cachedLogo(db)).toBe(`data:image/png;base64,${b64(PNG)}`);
    await syncLogo(db, P2, fetcher({ [P2]: new Blob([]) }).fetchBlob);
    expect(await cachedLogo(db)).toBe(`data:image/png;base64,${b64(PNG)}`);
  });

  it("a stored value that is not a data:image/(png|jpeg|webp) base64 URL is refused when read", async () => {
    const db = await freshDb();
    for (const dataUrl of [
      "data:text/html;base64,PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg==",
      "data:image/svg+xml;base64,PHN2Zz48L3N2Zz4=",
      'data:image/png;base64,AAAA" onerror="alert(1)',
      "javascript:alert(1)",
      "https://evil.test/logo.png",
    ]) {
      await setMeta(db, "logo", { path: P1, dataUrl });
      expect(await cachedLogo(db)).toBeNull();
    }
    await setMeta(db, "logo", "junk");
    expect(await cachedLogo(db)).toBeNull();
  });

  it("a stored value that is refused is fetched again even under the same path", async () => {
    const db = await freshDb();
    await setMeta(db, "logo", { path: P1, dataUrl: "data:text/html;base64,AAAA" });
    const f = fetcher({ [P1]: new Blob([PNG]) });
    await syncLogo(db, P1, f.fetchBlob);
    expect(f.calls).toEqual([P1]);
    expect(await cachedLogo(db)).toBe(`data:image/png;base64,${b64(PNG)}`);
  });
});

describe("the terminal keeps the logo in step (after bootstrap and each delta)", () => {
  function fakeWin() {
    const win = new EventTarget() as EventTarget & { navigator: { onLine: boolean }; document: EventTarget & { visibilityState: string } };
    win.navigator = { onLine: true };
    win.document = Object.assign(new EventTarget(), { visibilityState: "visible" });
    return win as unknown as Window;
  }
  const ok = <T,>(data: T): ActionResult<T> => ({ ok: true, data, warnings: [] });

  it("downloads company.logo_path after the bootstrap, a changed one after a delta, and removes it when the delta says null", async () => {
    let path: string | null = P1;
    const fetchJson = async (url: string): Promise<ActionResult<unknown>> => {
      const b = bootstrap();
      const company = { ...b.company, logo_path: path };
      if (url.startsWith("/api/pos/bootstrap")) return ok({ ...b, company, me: "u1" });
      if (url.startsWith("/api/pos/delta")) return ok({ ...b, company, me: "u1", items: [], deleted_items: [], customers: [], issues: [] });
      return ok({ signed_in: true });
    };
    const f = fetcher({ [P1]: new Blob([PNG]), [P2]: new Blob([JPEG]) });
    const t = createTerminal({ companyId: `${IDS.company}-logo-${Math.random()}`, terminalId: IDS.terminal, send: async () => ({ ok: false, code: "UNKNOWN" }),
      win: fakeWin(), fetchJson, now: () => new Date("2026-12-06T09:00:00Z"), locks: null, storage: null, session: null, fetchLogo: f.fetchBlob });
    await t.start();
    await vi.waitFor(async () => expect(await cachedLogo(t.db)).toBe(`data:image/png;base64,${b64(PNG)}`));
    path = P2;
    await t.refresh();
    await vi.waitFor(async () => expect(await cachedLogo(t.db)).toBe(`data:image/jpeg;base64,${b64(JPEG)}`));
    path = null;
    await t.refresh();
    await vi.waitFor(async () => expect(await cachedLogo(t.db)).toBeNull());
    expect(f.calls).toEqual([P1, P2]);
    t.stop();
  });
});
