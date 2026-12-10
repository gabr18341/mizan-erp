import { BrandLoader } from "./Loaders";

/** While the company shell streams in: the places of the phone bar and the side menu (no layout shift) and the Mizan scale weighing. */
export function ShellSkeleton() {
  return (
    <div className="mz-app" aria-busy="true">
      <div className="mz-mobilebar" />
      <div className="mz-sidebar" />
      <main className="mz-main">
        <BrandLoader />
      </main>
    </div>
  );
}
