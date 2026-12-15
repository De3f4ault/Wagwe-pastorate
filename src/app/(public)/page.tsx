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
    <main className="mx-auto max-w-3xl px-4 py-12 space-y-10">
      <section className="bg-[var(--brand-dark)] p-8 text-white">
        <p className="text-xs font-bold tracking-[0.25em] text-neutral-300 uppercase">
          {brand}
        </p>
        <h1 className="mt-3 text-4xl font-extrabold tracking-tight">{motto}</h1>
        <p className="mt-4 text-sm font-medium text-neutral-300">
          Service Times: {serviceTime}
        </p>
        <div className="mt-6 flex flex-wrap gap-3">
          <Link
            href="/give"
            className="bg-[var(--brand-red)] px-5 py-3 font-bold text-white"
          >
            Give Online
          </Link>
          <Link
            href="/register"
            className="border border-neutral-500 px-5 py-3 font-bold text-white"
          >
            Register
          </Link>
        </div>
      </section>

      <section className="space-y-4">
        <h2 className="text-2xl font-extrabold">Announcements</h2>
        <div className="space-y-3">
          {((announcements as AnnouncementRow[] | null) ?? []).map((a) => (
            <article key={a.id} className="border bg-white p-5">
              <div className="flex items-center justify-between gap-2">
                <h3 className="text-lg font-bold">{a.title}</h3>
                {a.is_pinned && (
                  <span className="bg-[var(--brand-red)] px-2 py-0.5 text-xs font-bold text-white uppercase">
                    Pinned
                  </span>
                )}
              </div>
              <p className="mt-2 whitespace-pre-line text-sm text-neutral-700">
                {a.body}
              </p>
            </article>
          ))}
          {(!announcements || announcements.length === 0) && (
            <p className="text-sm text-neutral-500">No announcements yet.</p>
          )}
        </div>
      </section>

      <section className="space-y-4">
        <h2 className="text-2xl font-extrabold">Upcoming Events</h2>
        <div className="space-y-3">
          {((events as EventRow[] | null) ?? []).map((ev) => (
            <article key={ev.id} className="border bg-white p-5">
              <h3 className="text-lg font-bold">{ev.title}</h3>
              <p className="mt-1 text-xs font-medium text-neutral-500">
                {new Date(ev.starts_at).toLocaleString()} · {ev.location}
              </p>
              <p className="mt-2 whitespace-pre-line text-sm text-neutral-700">
                {ev.description}
              </p>
            </article>
          ))}
          {(!events || events.length === 0) && (
            <p className="text-sm text-neutral-500">No upcoming events yet.</p>
          )}
        </div>
      </section>
    </main>
  );
}
