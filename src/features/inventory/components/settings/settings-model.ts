// The inventory settings' asked values (N-3). Pure, safe on the server and in the browser.

/** One control's change: the value asked, the server's value when it was asked, and whether the request is still in flight. */
export type Asked = { value: boolean; serverWas: boolean; inFlight: boolean };

/**
 * What a control shows. While its request is in flight: the asked value. Once saved: still the asked value until the page read carries
 * the server's change (a refresh caused by ANOTHER control's change does not carry it yet); then the server's value, which also shows a
 * later change made elsewhere. A refused change is removed by the caller, so the server's value shows again.
 */
export function shownValue(server: boolean, asked: Asked | undefined): boolean {
  if (!asked) return server;
  if (asked.inFlight) return asked.value;
  return server === asked.serverWas ? asked.value : server;
}
