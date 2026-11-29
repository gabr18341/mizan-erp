import localFont from "next/font/local";

/*
 * Self-hosted from the Fontsource packages (OFL-1.1), so builds never depend on reaching Google Fonts.
 * Each family is split into its Arabic and Latin files; the CSS stacks list Arabic first and the browser
 * takes each glyph from the first file that has it. next/font needs every path as a literal string.
 */
export const alexandriaArabic = localFont({
  src: "../../node_modules/@fontsource-variable/alexandria/files/alexandria-arabic-wght-normal.woff2",
  weight: "300 700",
  variable: "--font-alexandria-ar",
  display: "swap",
});

export const alexandriaLatin = localFont({
  src: "../../node_modules/@fontsource-variable/alexandria/files/alexandria-latin-wght-normal.woff2",
  weight: "300 700",
  variable: "--font-alexandria-lat",
  display: "swap",
});

export const plexArabic = localFont({
  src: [
    { path: "../../node_modules/@fontsource/ibm-plex-sans-arabic/files/ibm-plex-sans-arabic-arabic-400-normal.woff2", weight: "400" },
    { path: "../../node_modules/@fontsource/ibm-plex-sans-arabic/files/ibm-plex-sans-arabic-arabic-500-normal.woff2", weight: "500" },
    { path: "../../node_modules/@fontsource/ibm-plex-sans-arabic/files/ibm-plex-sans-arabic-arabic-600-normal.woff2", weight: "600" },
  ],
  variable: "--font-plex-ar",
  display: "swap",
});

export const plexLatin = localFont({
  src: [
    { path: "../../node_modules/@fontsource/ibm-plex-sans-arabic/files/ibm-plex-sans-arabic-latin-400-normal.woff2", weight: "400" },
    { path: "../../node_modules/@fontsource/ibm-plex-sans-arabic/files/ibm-plex-sans-arabic-latin-500-normal.woff2", weight: "500" },
    { path: "../../node_modules/@fontsource/ibm-plex-sans-arabic/files/ibm-plex-sans-arabic-latin-600-normal.woff2", weight: "600" },
  ],
  variable: "--font-plex-lat",
  display: "swap",
});

export const fontVariables = [alexandriaArabic, alexandriaLatin, plexArabic, plexLatin].map((f) => f.variable).join(" ");
