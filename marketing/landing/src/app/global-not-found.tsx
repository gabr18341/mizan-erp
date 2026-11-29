import type { Metadata } from "next";
import Link from "next/link";
import { LOGO_GOLD, LOGO_INK, LOGO_VIEWBOX_MARK } from "@/components/logo-paths";
import { fontVariables } from "./fonts";
import "./globals.css";

export const metadata: Metadata = {
  // Next adds the noindex tag to this page itself.
  title: "404 | ميزان Mizan",
};

/** Unmatched URLs have no language segment, so the page speaks both languages. */
export default function GlobalNotFound() {
  return (
    <html lang="ar" dir="rtl" className={fontVariables}>
      <body>
        <main className="wrap" style={{ minHeight: "100svh", display: "grid", placeContent: "center", gap: "28px", textAlign: "center" }}>
          {/* This page has its own root layout, so it draws the logo inline instead of using the sprite. */}
          <svg viewBox={LOGO_VIEWBOX_MARK} aria-hidden="true" style={{ height: 64, width: "auto", aspectRatio: "932 / 539", margin: "0 auto" }}>
            <path style={{ fill: "#ffffff" }} fillRule="evenodd" d={LOGO_INK} />
            <path style={{ fill: "#c8913a" }} fillRule="evenodd" d={LOGO_GOLD} />
          </svg>
          <h1 style={{ fontSize: "clamp(34px,5vw,56px)" }}>هذه الصفحة غير موجودة.</h1>
          <p className="lead" lang="en" dir="ltr" style={{ margin: "0 auto" }}>This page does not exist.</p>
          <div style={{ display: "flex", gap: "12px", justifyContent: "center", flexWrap: "wrap" }}>
            <Link className="btn lg" href="/">العودة إلى ميزان</Link>
            <Link className="btn lg ghost" href="/en" lang="en" hrefLang="en">Back to Mizan</Link>
          </div>
        </main>
      </body>
    </html>
  );
}
