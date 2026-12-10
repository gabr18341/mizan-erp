// «أدخل سعر الدولار اليوم» from any screen (nav round N1): the app shell owns the rate dialog (AppShell → RateWidget); a screen asks it to
// open with this window event instead of keeping a second dialog. The shell opens it only for a member who may enter rates. Browser only.
export const RATE_DIALOG_EVENT = "mizan:open-rate-dialog";

export function openRateDialog(): void {
  window.dispatchEvent(new Event(RATE_DIALOG_EVENT));
}
