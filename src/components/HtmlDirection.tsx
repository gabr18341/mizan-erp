"use client";

import { useEffect } from "react";

/** The static <html> is lang=ar dir=rtl; this keeps both in step when the English toggle is on. */
export function HtmlDirection({ locale }: { locale: string }) {
  useEffect(() => {
    document.documentElement.lang = locale;
    document.documentElement.dir = locale === "ar" ? "rtl" : "ltr";
  }, [locale]);
  return null;
}
