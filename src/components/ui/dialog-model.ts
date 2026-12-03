// What a modal dialog does when the browser closes it natively (Escape pressed three times in Chromium, the Android back gesture).
// A dialog that must stay open (dismissible=false: a request is in flight) is shown again and the parent is not told it closed.
export const nativeCloseAction = (dismissible: boolean): "close" | "reopen" => (dismissible ? "close" : "reopen");
