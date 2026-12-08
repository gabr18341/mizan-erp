import { social } from "@/lib/site";

/** Each network's own glyph, one colour (currentColor), on a 24-unit grid. */
const glyphs: Record<string, React.ReactNode> = {
  Facebook: <path d="M13.6 21.5v-8.3h2.8l.4-3.3h-3.2V7.8c0-.9.3-1.6 1.6-1.6h1.7V3.3c-.3 0-1.3-.1-2.5-.1-2.5 0-4.2 1.5-4.2 4.3v2.4H7.4v3.3h2.8v8.3z" fill="currentColor" />,
  LinkedIn: <path d="M5.1 3.3a2.1 2.1 0 1 1 0 4.2 2.1 2.1 0 0 1 0-4.2zM3.3 9.2h3.6v11.5H3.3zM9.2 9.2h3.4v1.6h.1c.5-.9 1.7-1.9 3.4-1.9 3.6 0 4.3 2.4 4.3 5.5v6.3h-3.6v-5.6c0-1.3 0-3-1.8-3s-2.1 1.4-2.1 2.9v5.7H9.2z" fill="currentColor" />,
  YouTube: <path fillRule="evenodd" d="M21.6 7.3a2.5 2.5 0 0 0-1.8-1.8C18.2 5 12 5 12 5s-6.2 0-7.8.5A2.5 2.5 0 0 0 2.4 7.3C2 8.9 2 12 2 12s0 3.1.4 4.7a2.5 2.5 0 0 0 1.8 1.8c1.6.5 7.8.5 7.8.5s6.2 0 7.8-.5a2.5 2.5 0 0 0 1.8-1.8c.4-1.6.4-4.7.4-4.7s0-3.1-.4-4.7zM10 15.1V8.9l5.3 3.1z" fill="currentColor" />,
  X: <path d="M17.7 3.2h3.1l-6.8 7.7 8 10.6h-6.3l-4.9-6.4-5.6 6.4H2.1l7.3-8.3L1.8 3.2h6.4l4.4 5.9zm-1.1 16.4h1.7L7.2 5H5.4z" fill="currentColor" />,
  Instagram: (
    <>
      <rect x="3.2" y="3.2" width="17.6" height="17.6" rx="5" fill="none" stroke="currentColor" strokeWidth="1.9" />
      <circle cx="12" cy="12" r="4.1" fill="none" stroke="currentColor" strokeWidth="1.9" />
      <circle cx="17.3" cy="6.7" r="1.2" fill="currentColor" />
    </>
  ),
};

/** The social accounts as round icon buttons; each link is named for screen readers. */
export function SocialLinks({ label, className }: { label: string; className: string }) {
  return (
    <ul className={className} aria-label={label}>
      {social.map((s) => (
        <li key={s.name}>
          <a href={s.url} target="_blank" rel="noopener me" aria-label={s.name} title={s.name}>
            <svg viewBox="0 0 24 24" aria-hidden="true">{glyphs[s.name]}</svg>
          </a>
        </li>
      ))}
    </ul>
  );
}
