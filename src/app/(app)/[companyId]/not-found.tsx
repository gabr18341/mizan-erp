import { NotFoundView } from "@/components/NotFoundView";

// notFound() from a company page (an invoice, a voucher, an item that does not exist): shown inside the company shell, sidebar kept.
export default function CompanyNotFound() {
  return <NotFoundView inset />;
}
