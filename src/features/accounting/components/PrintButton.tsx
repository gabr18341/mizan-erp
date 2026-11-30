"use client";

/** Browser print with the print stylesheet (PDF is the browser's "save as PDF"; no server-side PDF in this task). */
export function PrintButton({ label }: { label: string }) {
  return (
    <button type="button" className="mz-btn" onClick={() => window.print()}>
      {label}
    </button>
  );
}
