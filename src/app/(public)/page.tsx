import Link from "next/link";
import { createClient } from "@/lib/supabase/server";

export const dynamic = "force-dynamic";

interface SettingRow {
  key: string;
  value: string;
}

interface AnnouncementRow {
  id: string;
  title: string;
  body: string;
  is_pinned: boolean;
  published_at: string;
}

interface EventRow {
  id: string;
  title: string;
  description: string;
  starts_at: string;
  location: string;
}

export default async function HomePage() {
  const supabase = await createClient();

  const [{ data: settingsRows }, { data: announcements }, { data: events }] =
    await Promise.all([
      supabase
        .schema("wagwe" as never)
        .from("site_settings" as never)
        .select("key, value"),
      supabase
        .schema("wagwe" as never)
        .from("announcements" as never)
        .select("id, title, body, is_pinned, published_at")
        .order("is_pinned", { ascending: false })
        .order("published_at", { ascending: false })
        .limit(5),
      supabase
        .schema("wagwe" as never)
        .from("events" as never)
        .select("id, title, description, starts_at, location")
        .order("starts_at", { ascending: true })
        .limit(5),
    ]);

  const settings = Object.fromEntries(
    ((settingsRows as SettingRow[] | null) ?? []).map((r) => [r.key, r.value])
  );

  const brand = settings.brand ?? "WAGWE PASTORATE";
  const serviceTime = settings.service_time ?? "Sundays at 9:00 AM & 11:00 AM";
  const motto = settings.motto ?? "Rooted in Christ, Serving the Community";

  return (
    <main className="mx-auto max-w-4xl px-4 py-10 space-y-12">
      <section className="border-t-4 border-[var(--brand-gold)] bg-[var(--brand-burgundy)] p-8 md:p-10 text-white">
        <p className="text-xs font-semibold tracking-[0.25em] text-[#e6d5b8] uppercase">
          {brand}
        </p>
        <h1 className="mt-3 text-3xl md:text-4xl font-bold leading-tight">
          {motto}
        </h1>
        <p className="mt-4 border-l-2 border-[var(--brand-gold)] pl-3 text-sm text-neutral-100">
          Sunday Worship: {serviceTime}
        </p>
        <div className="mt-7 flex flex-wrap gap-3">
          <Link
            href="/give"
            className="bg-white px-5 py-2.5 text-sm font-bold text-[var(--brand-burgundy)] hover:bg-neutral-100"
          >
            Give Online
          </Link>
          <Link
            href="/register"
            className="border border-[#e6d5b8] px-5 py-2.5 text-sm font-bold text-white hover:bg-[var(--brand-burgundy-dark)]"
          >
            Member &amp; Welfare Registration
          </Link>
        </div>
      </section>

      <section className="border border-[var(--brand-border)] bg-white p-6 md:p-8">
        <p className="text-xs font-semibold tracking-[0.2em] text-[var(--brand-burgundy)] uppercase">
          Welcome
        </p>
        <h2 className="mt-1 text-2xl font-bold text-[var(--brand-dark)]">
          A Place of Worship, Fellowship &amp; Care
        </h2>
        <p className="mt-3 text-sm leading-relaxed text-neutral-700">
          Whether you are visiting for the first time or have walked with us for
          years, you are welcome at Wagwe Pastorate. Join us every Sunday for
          worship, stay informed on pastorate announcements and events, or use
          our online portal for stewardship and family registration.
        </p>
      </section>

      <div className="grid gap-10 md:grid-cols-2">
        <section className="space-y-4">
          <div className="border-b border-[var(--brand-border)] pb-2">
            <h2 className="text-2xl font-bold text-[var(--brand-dark)]">
              Announcements
            </h2>
          </div>
          <div className="space-y-4">
            {((announcements as AnnouncementRow[] | null) ?? []).map((a) => (
              <article
                key={a.id}
                className="border border-[var(--brand-border)] bg-white p-5"
              >
                <div className="flex items-start justify-between gap-2">
                  <h3 className="text-lg font-bold text-[var(--brand-dark)]">
                    {a.title}
                  </h3>
                  {a.is_pinned && (
                    <span className="bg-[var(--brand-burgundy)] px-2 py-0.5 text-[10px] font-bold tracking-wider text-white uppercase">
                      Pinned
                    </span>
                  )}
                </div>
                <p className="mt-2 whitespace-pre-line text-sm leading-relaxed text-neutral-700">
                  {a.body}
                </p>
              </article>
            ))}
            {(!announcements || announcements.length === 0) && (
              <p className="border border-[var(--brand-border)] bg-white p-5 text-sm text-neutral-500">
                No announcements at this time.
              </p>
            )}
          </div>
        </section>

        <section className="space-y-4">
          <div className="border-b border-[var(--brand-border)] pb-2">
            <h2 className="text-2xl font-bold text-[var(--brand-dark)]">
              Upcoming Events
            </h2>
          </div>
          <div className="space-y-4">
            {((events as EventRow[] | null) ?? []).map((ev) => (
              <article
                key={ev.id}
                className="border border-[var(--brand-border)] bg-white p-5"
              >
                <h3 className="text-lg font-bold text-[var(--brand-dark)]">
                  {ev.title}
                </h3>
                <p className="mt-1 text-xs font-semibold tracking-wide text-[var(--brand-burgundy)] uppercase">
                  {new Date(ev.starts_at).toLocaleString()} · {ev.location}
                </p>
                <p className="mt-2 whitespace-pre-line text-sm leading-relaxed text-neutral-700">
                  {ev.description}
                </p>
              </article>
            ))}
            {(!events || events.length === 0) && (
              <p className="border border-[var(--brand-border)] bg-white p-5 text-sm text-neutral-500">
                No upcoming events scheduled.
              </p>
            )}
          </div>
        </section>
      </div>
    </main>
  );
}
