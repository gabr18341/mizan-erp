/**
 * The key of a new authenticator (two-step verification, T005 Task 13b): GoTrue's QR (an SVG data URL; the CSP allows data: images)
 * on a white square so a phone camera reads it in the dark theme too, and the same secret as text for typing by hand.
 */
export function TotpKey({ qr, secret, alt, secretLabel }: { qr: string; secret: string; alt: string; secretLabel: string }) {
  return (
    <div className="mz-stack">
      {/* a data: URL, not an optimizable asset */}
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img className="mz-auth-totp__qr" src={qr} alt={alt} width={200} height={200} />
      <p className="mz-meta">{secretLabel}</p>
      <code className="mz-auth-totp__secret" dir="ltr" data-testid="totp-secret">{secret}</code>
    </div>
  );
}
