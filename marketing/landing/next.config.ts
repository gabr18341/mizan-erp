import path from "node:path";
import type { NextConfig } from "next";

// This project lives inside the app repository, whose lockfile would otherwise be taken as the root
// and pull the app's src/ (including its proxy) into this build.
const root = path.join(__dirname);

const nextConfig: NextConfig = {
  turbopack: { root },
  outputFileTracingRoot: root,
  poweredByHeader: false,
  // The only root layout sits under [lang], so unmatched URLs get app/global-not-found.tsx.
  experimental: { globalNotFound: true },
  reactStrictMode: true,
  // Arabic is served at the site root; /ar would duplicate it.
  async redirects() {
    return [
      { source: "/ar", destination: "/", permanent: true },
      { source: "/ar/tour", destination: "/tour", permanent: true },
      { source: "/ar/about", destination: "/about", permanent: true },
      { source: "/ar/contact", destination: "/contact", permanent: true },
      { source: "/ar/course", destination: "/course", permanent: true },
    ];
  },
  async rewrites() {
    return [
      { source: "/", destination: "/ar" },
      { source: "/tour", destination: "/ar/tour" },
      { source: "/about", destination: "/ar/about" },
      { source: "/contact", destination: "/ar/contact" },
      { source: "/course", destination: "/ar/course" },
    ];
  },
  async headers() {
    return [
      {
        source: "/:path*",
        headers: [
          { key: "X-Content-Type-Options", value: "nosniff" },
          { key: "X-Frame-Options", value: "DENY" },
          { key: "Referrer-Policy", value: "strict-origin-when-cross-origin" },
          { key: "Permissions-Policy", value: "camera=(), microphone=(), geolocation=()" },
        ],
      },
    ];
  },
};

export default nextConfig;
