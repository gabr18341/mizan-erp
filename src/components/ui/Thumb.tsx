"use client";

import { useState } from "react";
import { Icon } from "./Icon";

/**
 * An item's picture in a box of a fixed size, so nothing moves when it arrives. No address yet, none at all, or a picture that does not load: the box with a
 * plain icon stands in its place. sm = a row of a list or a picker (40 px), md = a card of the till (56 px), lg = the item's own page (up to 320 px).
 * `alt` is empty where the item's name stands beside it.
 */
export function Thumb({ src, alt = "", size = "sm", testId }: { src: string | null | undefined; alt?: string; size?: "sm" | "md" | "lg"; testId?: string }) {
  const [bad, setBad] = useState<string | null>(null);
  const shown = src && bad !== src ? src : null;
  return (
    <span className={`mz-thumb mz-thumb--${size}`} data-testid={testId} data-state={shown ? "image" : "none"}>
      {/* a private object behind a signed link, or the till's own copy: next/image cannot serve either */}
      {/* eslint-disable-next-line @next/next/no-img-element */}
      {shown ? <img src={shown} alt={alt} loading={size === "lg" ? "eager" : "lazy"} decoding="async" onError={() => setBad(shown)} /> : <Icon name="box" size={size === "lg" ? "lg" : "md"} />}
    </span>
  );
}
