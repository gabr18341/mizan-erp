import localFont from "next/font/local";

/*
 * Self-hosted from the Fontsource packages (OFL-1.1), so builds never depend on reaching Google Fonts.
 * Each family is split into an Arabic and a Latin file, each limited to its unicode-range, so a page only
 * downloads the scripts it shows. The CSS stacks list Arabic then Latin, and the browser takes each glyph
 * from the first face that covers it. Only the Latin faces get next/font's metric-matched fallback: a
 * fallback after the Arabic face would catch every Latin letter and digit before the Latin face is reached.
 * Only the Arabic faces are preloaded (Arabic is the default page); the Latin faces load on first use, which
 * keeps slow connections from downloading every file up front. next/font needs every path and option as a literal.
 */

export const alexandriaArabic = localFont({
  src: "../../node_modules/@fontsource-variable/alexandria/files/alexandria-arabic-wght-normal.woff2",
  weight: "300 700",
  variable: "--font-alexandria-ar",
  display: "swap",
  adjustFontFallback: false,
  declarations: [
    {
      prop: "unicode-range",
      value:
        "U+0600-06FF,U+0750-077F,U+0870-088E,U+0890-0891,U+0897-08E1,U+08E3-08FF,U+200C-200E,U+2010-2011,U+204F,U+2E41,U+FB50-FDFF,U+FE70-FE74,U+FE76-FEFC",
    },
  ],
});

export const alexandriaLatin = localFont({
  src: "../../node_modules/@fontsource-variable/alexandria/files/alexandria-latin-wght-normal.woff2",
  weight: "300 700",
  variable: "--font-alexandria-lat",
  display: "swap",
  preload: false,
  declarations: [
    {
      prop: "unicode-range",
      value:
        "U+0000-00FF,U+0131,U+0152-0153,U+02BB-02BC,U+02C6,U+02DA,U+02DC,U+0304,U+0308,U+0329,U+2000-206F,U+20AC,U+2122,U+2191,U+2193,U+2212,U+2215,U+FEFF,U+FFFD",
    },
  ],
});

export const plexArabic = localFont({
  src: [
    { path: "../../node_modules/@fontsource/ibm-plex-sans-arabic/files/ibm-plex-sans-arabic-arabic-400-normal.woff2", weight: "400" },
    { path: "../../node_modules/@fontsource/ibm-plex-sans-arabic/files/ibm-plex-sans-arabic-arabic-500-normal.woff2", weight: "500" },
    { path: "../../node_modules/@fontsource/ibm-plex-sans-arabic/files/ibm-plex-sans-arabic-arabic-600-normal.woff2", weight: "600" },
  ],
  variable: "--font-plex-ar",
  display: "swap",
  adjustFontFallback: false,
  declarations: [
    {
      prop: "unicode-range",
      value:
        "U+0600-06FF,U+0750-077F,U+0870-088E,U+0890-0891,U+0897-08E1,U+08E3-08FF,U+200C-200E,U+2010-2011,U+204F,U+2E41,U+FB50-FDFF,U+FE70-FE74,U+FE76-FEFC",
    },
  ],
});

export const plexLatin = localFont({
  src: [
    { path: "../../node_modules/@fontsource/ibm-plex-sans-arabic/files/ibm-plex-sans-arabic-latin-400-normal.woff2", weight: "400" },
    { path: "../../node_modules/@fontsource/ibm-plex-sans-arabic/files/ibm-plex-sans-arabic-latin-500-normal.woff2", weight: "500" },
    { path: "../../node_modules/@fontsource/ibm-plex-sans-arabic/files/ibm-plex-sans-arabic-latin-600-normal.woff2", weight: "600" },
  ],
  variable: "--font-plex-lat",
  display: "swap",
  preload: false,
  declarations: [
    {
      prop: "unicode-range",
      value:
        "U+0000-00FF,U+0131,U+0152-0153,U+02BB-02BC,U+02C6,U+02DA,U+02DC,U+0304,U+0308,U+0329,U+2000-206F,U+20AC,U+2122,U+2191,U+2193,U+2212,U+2215,U+FEFF,U+FFFD",
    },
  ],
});

/*
 * KO Banzeen (Protype Foundry; see fonts/README.md for its licence): the large Arabic headings only. Arabic letters only,
 * one weight; digits and Latin fall through to Alexandria, which sits after it in the heading stack.
 */
export const banzeen = localFont({
  src: "./fonts/ko-banzeen-normal.otf",
  weight: "400",
  variable: "--font-banzeen",
  display: "swap",
  adjustFontFallback: false,
  declarations: [
    {
      prop: "unicode-range",
      value: "U+0600-065F,U+066A-06FF,U+0750-077F,U+200C-200E,U+FB50-FDFF,U+FE70-FEFC",
    },
  ],
});

export const fontVariables = [alexandriaArabic, alexandriaLatin, plexArabic, plexLatin, banzeen].map((f) => f.variable).join(" ");
