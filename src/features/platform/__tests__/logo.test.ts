import { describe, expect, it } from "vitest";
import { isLogoPath, LOGO_MAX_BYTES, LOGO_TYPES, logoExtension, logoProblem } from "../logo";

const C = "00000000-0000-4000-8000-000000000001";
const U = "11111111-2222-4333-8444-555555555555";

describe("logoProblem (Task 6: what the company-logos bucket accepts)", () => {
  it("accepts PNG, JPEG and WebP up to 200 KB", () => {
    for (const type of LOGO_TYPES) expect(logoProblem({ type, size: 10_000 })).toBeNull();
    expect(logoProblem({ type: "image/png", size: LOGO_MAX_BYTES })).toBeNull();
    expect(LOGO_MAX_BYTES).toBe(200_000);
    expect(LOGO_MAX_BYTES).toBeLessThanOrEqual(204_800); // never more than the bucket's file_size_limit
  });
  it("refuses SVG, GIF, PDF and an unknown type", () => {
    for (const type of ["image/svg+xml", "image/gif", "application/pdf", ""]) expect(logoProblem({ type, size: 1000 })).toBe("type");
  });
  it("refuses an empty file and one over 200 KB", () => {
    expect(logoProblem({ type: "image/png", size: 0 })).toBe("size");
    expect(logoProblem({ type: "image/png", size: LOGO_MAX_BYTES + 1 })).toBe("size");
  });
  it("names the object with the extension the policy accepts", () => {
    expect([logoExtension("image/png"), logoExtension("image/jpeg"), logoExtension("image/webp")]).toEqual(["png", "jpg", "webp"]);
  });
  it("isLogoPath: only <company>/logo/<uuid>.(png|jpg|webp)", () => {
    expect(isLogoPath(C, `${C}/logo/${U}.png`)).toBe(true);
    expect(isLogoPath(C, `${C}/logo/${U}.jpg`)).toBe(true);
    expect(isLogoPath(C, `${C}/logo/${U}.svg`)).toBe(false);
    expect(isLogoPath(C, `${C}/x.png`)).toBe(false);
    expect(isLogoPath(C, `${C}/logo/../${U}.png`)).toBe(false);
    expect(isLogoPath(C, `${U}/logo/${U}.png`)).toBe(false);
    expect(isLogoPath(".*", `${C}/logo/${U}.png`)).toBe(false); // the company id is not a pattern
    expect(isLogoPath(C, null)).toBe(false);
  });
});
