// A date field that holds text which is no date (31/11/2026, or 14/11 left unfinished) hands its form "" - the same as an empty field. Unless something stops
// it, the form is then sent without the day the person believes he wrote. Every DateInput stops the submit of its own form (stopSubmit); a button that saves
// without submitting asks stopAtUnreadDate first.

/** On the visible field while its text is not a date the field takes. */
export const UNREAD_DATE = "data-unread-date";
const SAY = "mz-date:say";

/** The submit of a form that holds such a field goes nowhere: not to the form's own handler (React listens further out), nor to the server. The first of them is given the focus. */
export function stopSubmit(e: Pick<Event, "defaultPrevented" | "preventDefault" | "stopPropagation">, field: { focus: () => void }): void {
  if (!e.defaultPrevented) field.focus();
  e.preventDefault();
  e.stopPropagation();
}

/** For a button that saves without a submit: true when a date on the screen cannot be read (its field then says so and has the focus): do not save. Behind an open dialog no field can be reached, so only the dialog's own count. */
export function stopAtUnreadDate(within: ParentNode = document.querySelector("dialog[open]") ?? document): boolean {
  // Next keeps the page before this one in the document, hidden
  const fields = [...within.querySelectorAll<HTMLElement>(`[${UNREAD_DATE}]`)].filter((f) => f.getClientRects().length > 0);
  for (const f of fields) f.dispatchEvent(new CustomEvent(SAY));
  fields[0]?.focus();
  return fields.length > 0;
}
/** The field's side of it. */
export function onSay(field: HTMLElement, say: () => void): () => void {
  field.addEventListener(SAY, say);
  return () => field.removeEventListener(SAY, say);
}
