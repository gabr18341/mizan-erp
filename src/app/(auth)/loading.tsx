import { AuthLoader } from "@/components/Loaders";

// Moving between login, signup and the password pages: the scale weighs inside the auth frame until the page is ready.
export default function AuthLoading() {
  return <AuthLoader />;
}
