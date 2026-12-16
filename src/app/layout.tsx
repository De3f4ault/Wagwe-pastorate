import type { Metadata } from "next";
import Link from "next/link";
import "./globals.css";

export const metadata: Metadata = {
  title: "Wagwe Pastorate",
  description:
    "The Wagwe Pastorate: service times, announcements, events, giving, and registration.",
};

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="en">
      <body className="flex min-h-screen flex-col bg-[var(--brand-bg)] text-[var(--brand-dark)] antialiased">
        <header className="border-b border-[var(--brand-border)] bg-white">
          <div className="mx-auto flex max-w-4xl items-center justify-between px-4 py-4">
            <Link
              href="/"
              className="flex items-center gap-2.5 font-serif text-lg font-bold tracking-wide text-[var(--brand-burgundy)]"
            >
              <span
                aria-hidden="true"
                className="inline-flex h-7 w-7 items-center justify-center bg-[var(--brand-burgundy)] text-sm text-[#e6d5b8]"
              >
                ✝
              </span>
              WAGWE PASTORATE
            </Link>
            <nav className="flex items-center gap-6 text-sm font-medium text-neutral-700">
              <Link href="/" className="hover:text-[var(--brand-burgundy)]">
                Home
              </Link>
              <Link href="/give" className="hover:text-[var(--brand-burgundy)]">
                Give
              </Link>
              <Link href="/register" className="hover:text-[var(--brand-burgundy)]">
                Register
              </Link>
            </nav>
          </div>
        </header>

        <div className="flex-1">{children}</div>

        <footer className="mt-16 border-t border-[var(--brand-border)] bg-[var(--brand-dark)] text-neutral-300">
          <div className="mx-auto flex max-w-4xl flex-col justify-between gap-4 px-4 py-8 text-sm md:flex-row md:items-center">
            <div>
              <p className="font-serif font-bold tracking-wide text-white">
                WAGWE PASTORATE
              </p>
              <p className="mt-1 text-xs text-neutral-400">
                Rooted in Christ, Serving the Community
              </p>
            </div>
            <div className="flex items-center gap-6 text-xs text-neutral-400">
              <Link href="/give" className="hover:text-white">
                Give
              </Link>
              <Link href="/register" className="hover:text-white">
                Register
              </Link>
              <Link href="/admin" className="hover:text-white">
                Admin
              </Link>
            </div>
          </div>
        </footer>
      </body>
    </html>
  );
}
