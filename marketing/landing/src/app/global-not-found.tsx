import type { Metadata } from "next";
import Link from "next/link";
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
          <svg viewBox="0 0 40 40" aria-hidden="true" style={{ width: 72, height: 72, margin: "0 auto", color: "#dcedea" }}>
            <path d="M20 7v24M11 33h18M6 13h28M6 13l-4 10h8zM34 13l-4 10h8z" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" />
            <circle cx="20" cy="7" r="2.4" fill="#c8913a" />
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
