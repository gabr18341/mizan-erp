// Printing through a hidden iframe (TRD 04 §9): the receipt document is written into an off-screen frame and that frame's
// print() opens the browser's print dialog (the system's default printer). The frame is removed after printing.
export function printHtml(html: string, doc: Document = document): Promise<void> {
  return new Promise((resolve, reject) => {
    const frame = doc.createElement("iframe");
    frame.setAttribute("aria-hidden", "true");
    frame.setAttribute("tabindex", "-1");
    frame.title = "print";
    Object.assign(frame.style, { position: "fixed", insetInlineEnd: "0", bottom: "0", width: "0", height: "0", border: "0", visibility: "hidden" });
    const done = () => {
      setTimeout(() => frame.remove(), 1000);
      resolve();
    };
    frame.onload = () => {
      const win = frame.contentWindow;
      if (!win) return reject(new Error("print frame"));
      win.addEventListener("afterprint", done, { once: true });
      try {
        win.focus();
        win.print();
        // some browsers never fire afterprint for a frame: print() returned, so the dialog is closed
        setTimeout(done, 0);
      } catch (err) {
        frame.remove();
        reject(err);
      }
    };
    frame.srcdoc = html;
    doc.body.appendChild(frame);
  });
}
