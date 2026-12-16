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
      <body className="min-h-screen bg-[var(--brand-bg)] text-[var(--brand-dark)] antialiased">
        <header className="border-b border-[var(--brand-border)] bg-white">
          <div className="mx-auto flex max-w-4xl items-center justify-between px-4 py-4">
            <Link
              href="/"
              className="font-serif text-lg font-bold tracking-wide text-[var(--brand-burgundy)]"
            >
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
        {children}
      </body>
    </html>
  );
}
