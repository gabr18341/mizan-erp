"use client";

import { useEffect, useState } from "react";
import { Thumb } from "@/components/ui/Thumb";
import { imageLinks } from "./item-image-links";

/** An item's picture by its path in item-images: the box at once, the picture when its link is there (item-image-links.ts). */
export function ItemThumb({ companyId, path, alt, size, testId }: { companyId: string; path: string | null | undefined; alt?: string; size?: "sm" | "lg"; testId?: string }) {
  const [got, setGot] = useState<{ path: string; url: string | null } | null>(null);
  useEffect(() => {
    if (!path) return;
    let live = true;
    void imageLinks.link(companyId, path).then((url) => { if (live) setGot({ path, url }); });
    return () => { live = false; };
  }, [companyId, path]);
  return <Thumb src={path && got?.path === path ? got.url : null} alt={alt} size={size} testId={testId} />;
}

/** The picture of a search's option: a box only when some option of the list has a picture. */
export const optionPicture = (companyId: string, items: readonly { thumbPath?: string | null }[], path: string | null | undefined) =>
  items.some((i) => i.thumbPath) ? <ItemThumb companyId={companyId} path={path} /> : undefined;
