import Image from "next/image";
import type { ReactNode } from "react";

/**
 * Real screenshots of the app (its own components with an invented shop's data, December 2026), in public/screens.
 * The alt text of each is the string `<key>a` in i18n/strings.ts; the JSON-LD lists them too.
 * Desktop shots are 1600x1000, the phone 780x1560.
 */
export const shots = [
  { key: "s1", src: "/screens/dashboard.webp", w: 1600, h: 1000 },
  { key: "s7", src: "/screens/phone.webp", w: 780, h: 1560 },
  { key: "s2", src: "/screens/pos.webp", w: 1600, h: 1000 },
  { key: "s3", src: "/screens/pos-offline.webp", w: 1600, h: 1000 },
  { key: "s4", src: "/screens/invoices.webp", w: 1600, h: 1000 },
  { key: "s5", src: "/screens/debts.webp", w: 1600, h: 1000 },
  { key: "s6", src: "/screens/items.webp", w: 1600, h: 1000 },
] as const;

export type ShotKey = (typeof shots)[number]["key"];
export const shot = (key: ShotKey) => shots.find((s) => s.key === key)!;

/** The offline point-of-sale demo video (recorded from the app) and its poster frame. */
export const demoVideo = { src: "/screens/pos-offline.mp4", poster: "/screens/pos-offline-video-poster.webp", w: 1280, h: 800, seconds: 48 };

/** A browser window around a screen of the app: the address bar names the app's real address. */
export function AppFrame({ children, className = "" }: { children: ReactNode; className?: string }) {
  return (
    <div className={`appframe ${className}`}>
      <div className="appframe-bar" aria-hidden="true">
        <i></i><i></i><i></i>
        <span dir="ltr">app.mizan-erp-sd.com</span>
      </div>
      <div className="appframe-view">{children}</div>
    </div>
  );
}

/** One screenshot at its true ratio. */
export function Shot({ src, w, h, alt, sizes, priority = false }: { src: string; w: number; h: number; alt: string; sizes: string; priority?: boolean }) {
  return <Image src={src} alt={alt} width={w} height={h} sizes={sizes} priority={priority} />;
}
