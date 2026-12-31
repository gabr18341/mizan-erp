import { BrandLoader } from "./Loaders";
import { FoldedPlace } from "./ui/FoldedPlace";

/** While the company shell streams in: the places of the phone bar, the side menu and the desktop top bar (no layout shift) and the Mizan scale weighing. */
export function ShellSkeleton() {
  return (
    <div className="mz-app" aria-busy="true">
      <FoldedPlace />
      <div className="mz-mobilebar" />
      <div className="mz-sidebar" />
      <div className="mz-column">
        <div className="mz-topbar" />
        <main className="mz-main">
          <BrandLoader />
        </main>
      </div>
    </div>
  );
}
