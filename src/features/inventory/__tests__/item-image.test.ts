import { describe, expect, it, vi } from "vitest";
import { ITEM_LINKS_MAX, isItemImagePath, sniffImage } from "@/lib/inventory/item-image";
import { createImageLinks } from "../components/item-image-links";
import { fitWithin, squeeze } from "../components/shrink-image";

const C = "0b0e7a10-0000-4000-8000-000000000001";
const I = "0b0e7a10-0000-4000-8000-000000000002";
const path = (n: number, ext = "webp") => `${C}/items/${I}/0b0e7a10-0000-4000-8000-${String(n).padStart(12, "0")}.${ext}`;
const blob = (size: number, type: string) => new Blob([new Uint8Array(size)], { type });

describe("the names and the kinds of an item's image", () => {
  it("takes only this company's own path, with one of the three endings", () => {
    expect(isItemImagePath(C, path(1))).toBe(true);
    expect(isItemImagePath(C, path(1, "jpg"))).toBe(true);
    for (const bad of [path(1, "svg"), `${path(1)}/x`, `../${path(1)}`, path(1).replace("/items/", "/logo/"), "", null, 5]) expect(isItemImagePath(C, bad)).toBe(false);
    expect(isItemImagePath(I, path(1))).toBe(false);
  });
  it("reads the kind from the first bytes, whatever the file calls itself", () => {
    expect(sniffImage(new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))).toBe("image/png");
    expect(sniffImage(new Uint8Array([0xff, 0xd8, 0xff, 0xe0]))).toBe("image/jpeg");
    expect(sniffImage(new TextEncoder().encode("RIFF\0\0\0\0WEBPVP8 "))).toBe("image/webp");
    expect(sniffImage(new TextEncoder().encode("<svg xmlns='x'><script/></svg>"))).toBeNull();
    expect(sniffImage(new Uint8Array())).toBeNull();
  });
});

describe("made small on the device", () => {
  it("the longest side goes to the bound, the shape stays, a small picture is never blown up", () => {
    expect(fitWithin(4000, 3000, 800)).toEqual({ width: 800, height: 600 });
    expect(fitWithin(300, 1200, 96)).toEqual({ width: 24, height: 96 });
    expect(fitWithin(50, 40, 800)).toEqual({ width: 50, height: 40 });
    expect(fitWithin(5000, 1, 96)).toEqual({ width: 96, height: 1 });
  });
  it("takes the first quality that is small enough", async () => {
    const encode = vi.fn(async (type: string, q: number) => blob(q > 0.6 ? 150 : 90, type));
    const out = await squeeze(encode, 100, 300);
    expect([out?.size, out?.type]).toEqual([90, "image/webp"]);
    expect(encode.mock.calls.map((c) => c[1])).toEqual([0.82, 0.7, 0.55]);
  });
  it("a browser that cannot write WebP answers PNG: JPEG is written instead", async () => {
    const out = await squeeze(async (type) => blob(type === "image/webp" ? 900 : 80, type === "image/webp" ? "image/png" : type), 100, 300);
    expect([out?.size, out?.type]).toEqual([80, "image/jpeg"]);
  });
  it("still too large at the lowest quality: the smallest one while storage takes it, else none", async () => {
    expect((await squeeze(async (type, q) => blob(Math.round(q * 300), type), 100, 300))?.size).toBe(120);
    expect(await squeeze(async (type) => blob(400, type), 100, 300)).toBeNull();
    expect(await squeeze(async () => null, 100, 300)).toBeNull();
  });
});

describe("the links of the pictures on screen", () => {
  it("asks for all of a list in one request, once each, and never again while a link is good", async () => {
    let at = 0;
    const fetcher = vi.fn(async (_: string, paths: string[]) => Object.fromEntries(paths.map((p) => [p, `https://files.test/${p}`])));
    const links = createImageLinks(fetcher, () => at, 0);
    const many = Array.from({ length: 50 }, (_, i) => path(i));
    const urls = await Promise.all([...many, many[0]].map((p) => links.link(C, p)));
    expect(fetcher).toHaveBeenCalledTimes(1);
    expect(fetcher.mock.calls[0][1]).toEqual(many);
    expect(urls[50]).toBe(`https://files.test/${many[0]}`);
    await links.link(C, many[3]);
    expect(fetcher).toHaveBeenCalledTimes(1);
    at = 51 * 60_000; // the link is about to end
    await links.link(C, many[3]);
    expect(fetcher).toHaveBeenCalledTimes(2);
  });
  it("a longer list goes in requests of the size the server takes; companies never share one", async () => {
    const fetcher = vi.fn(async () => ({}));
    const links = createImageLinks(fetcher, () => 0, 0);
    await Promise.all([...Array.from({ length: ITEM_LINKS_MAX + 1 }, (_, i) => links.link(C, path(i))), links.link(I, "other")]);
    expect(fetcher.mock.calls.map((c: unknown[]) => [c[0], (c[1] as string[]).length])).toEqual([[C, ITEM_LINKS_MAX], [C, 1], [I, 1]]);
  });
  it("a request that fails, or a picture without a link, is none for a while: the box stays and nothing is thrown", async () => {
    let at = 0;
    const fetcher = vi.fn(async (): Promise<Record<string, string>> => { throw new Error("offline"); });
    const links = createImageLinks(fetcher, () => at, 0);
    expect(await links.link(C, path(1))).toBeNull();
    expect(await links.link(C, path(1))).toBeNull();
    expect(fetcher).toHaveBeenCalledTimes(1);
    at = 61_000;
    await links.link(C, path(1));
    expect(fetcher).toHaveBeenCalledTimes(2);
  });
});
