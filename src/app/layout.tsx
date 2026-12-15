import type { Metadata } from "next";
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
      <body className="min-h-screen bg-[var(--brand-bg)] text-[#171717] antialiased">
        {children}
      </body>
    </html>
  );
}
