"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import { createClient } from "@/lib/supabase/client";
import { logAudit } from "@/lib/audit";

interface SettingRow {
  key: string;
  value: string;
}

interface AnnouncementRow {
  id: string;
  title: string;
  body: string;
  is_pinned: boolean;
}

interface EventRow {
  id: string;
  title: string;
  description: string;
  starts_at: string;
  location: string;
}

export function AdminContentSection({
  settings,
  announcements,
  events,
}: {
  settings: SettingRow[];
  announcements: AnnouncementRow[];
  events: EventRow[];
}) {
  const router = useRouter();
  const map = Object.fromEntries(settings.map((s) => [s.key, s.value]));

  const [brand, setBrand] = useState(map.brand ?? "WAGWE PASTORATE");
  const [serviceTime, setServiceTime] = useState(map.service_time ?? "");
  const [motto, setMotto] = useState(map.motto ?? "");
  const [savingSettings, setSavingSettings] = useState(false);

  const [annTitle, setAnnTitle] = useState("");
  const [annBody, setAnnBody] = useState("");
  const [annPinned, setAnnPinned] = useState(false);

  const [evTitle, setEvTitle] = useState("");
  const [evDesc, setEvDesc] = useState("");
  const [evStarts, setEvStarts] = useState("");
  const [evLocation, setEvLocation] = useState("");

  async function saveSettings(e: React.FormEvent) {
    e.preventDefault();
    setSavingSettings(true);
    const supabase = createClient();
    await Promise.all([
      supabase
        .schema("wagwe" as never)
        .from("site_settings" as never)
        .update({ value: brand } as never)
        .eq("key", "brand"),
      supabase
        .schema("wagwe" as never)
        .from("site_settings" as never)
        .update({ value: serviceTime } as never)
        .eq("key", "service_time"),
      supabase
        .schema("wagwe" as never)
        .from("site_settings" as never)
        .update({ value: motto } as never)
        .eq("key", "motto"),
    ]);
    await logAudit(supabase, {
      action: "site_settings.updated",
      targetTable: "site_settings",
    });
    setSavingSettings(false);
    router.refresh();
  }

  async function addAnnouncement(e: React.FormEvent) {
    e.preventDefault();
    const supabase = createClient();
    await supabase
      .schema("wagwe" as never)
      .from("announcements" as never)
      .insert({ title: annTitle, body: annBody, is_pinned: annPinned } as never);
    setAnnTitle("");
    setAnnBody("");
    setAnnPinned(false);
    router.refresh();
  }

  async function deleteAnnouncement(id: string) {
    const supabase = createClient();
    await supabase
      .schema("wagwe" as never)
      .from("announcements" as never)
      .delete()
      .eq("id", id);
    await logAudit(supabase, {
      action: "announcement.deleted",
      targetTable: "announcements",
      targetId: id,
    });
    router.refresh();
  }

  async function addEvent(e: React.FormEvent) {
    e.preventDefault();
    const supabase = createClient();
    await supabase
      .schema("wagwe" as never)
      .from("events" as never)
      .insert({
        title: evTitle,
        description: evDesc,
        starts_at: new Date(evStarts).toISOString(),
        location: evLocation,
      } as never);
    setEvTitle("");
    setEvDesc("");
    setEvStarts("");
    setEvLocation("");
    router.refresh();
  }

  async function deleteEvent(id: string) {
    const supabase = createClient();
    await supabase
      .schema("wagwe" as never)
      .from("events" as never)
      .delete()
      .eq("id", id);
    await logAudit(supabase, {
      action: "event.deleted",
      targetTable: "events",
      targetId: id,
    });
    router.refresh();
  }

  return (
    <div className="space-y-10 border-t pt-10">
      {/* Site Settings */}
      <section className="space-y-3">
        <h2 className="text-xl font-bold">Site Settings</h2>
        <form onSubmit={saveSettings} className="grid gap-4 border bg-white p-5 md:grid-cols-3">
          <div>
            <label className="block text-xs font-bold uppercase">Brand</label>
            <input
              type="text"
              value={brand}
              onChange={(e) => setBrand(e.target.value)}
              required
              className="mt-1 w-full border p-2 text-sm"
            />
          </div>
          <div>
            <label className="block text-xs font-bold uppercase">Service Time</label>
            <input
              type="text"
              value={serviceTime}
              onChange={(e) => setServiceTime(e.target.value)}
              required
              className="mt-1 w-full border p-2 text-sm"
            />
          </div>
          <div>
            <label className="block text-xs font-bold uppercase">Motto</label>
            <input
              type="text"
              value={motto}
              onChange={(e) => setMotto(e.target.value)}
              required
              className="mt-1 w-full border p-2 text-sm"
            />
          </div>
          <div className="md:col-span-3">
            <button
              type="submit"
              disabled={savingSettings}
              className="bg-[var(--brand-dark)] px-4 py-2 text-sm font-bold text-white disabled:opacity-50"
            >
              {savingSettings ? "Saving..." : "Save Settings"}
            </button>
          </div>
        </form>
      </section>

      {/* Announcements */}
      <section className="space-y-3">
        <h2 className="text-xl font-bold">Announcements ({announcements.length})</h2>
        <form onSubmit={addAnnouncement} className="space-y-3 border bg-white p-5">
          <input
            type="text"
            placeholder="Announcement title"
            value={annTitle}
            onChange={(e) => setAnnTitle(e.target.value)}
            required
            className="w-full border p-2 text-sm"
          />
          <textarea
            placeholder="Announcement details..."
            value={annBody}
            onChange={(e) => setAnnBody(e.target.value)}
            required
            rows={2}
            className="w-full border p-2 text-sm"
          />
          <div className="flex items-center justify-between">
            <label className="flex items-center gap-2 text-sm">
              <input
                type="checkbox"
                checked={annPinned}
                onChange={(e) => setAnnPinned(e.target.checked)}
              />
              Pin to top
            </label>
            <button
              type="submit"
              className="bg-[var(--brand-red)] px-4 py-2 text-sm font-bold text-white"
            >
              Post Announcement
            </button>
          </div>
        </form>
        <div className="space-y-2">
          {announcements.map((a) => (
            <div key={a.id} className="flex items-center justify-between border bg-white p-3 text-sm">
              <div>
                <span className="font-bold">{a.title}</span>
                {a.is_pinned && (
                  <span className="ml-2 bg-[var(--brand-red)] px-1.5 py-0.5 text-[10px] font-bold text-white uppercase">
                    Pinned
                  </span>
                )}
              </div>
              <button
                type="button"
                onClick={() => deleteAnnouncement(a.id)}
                className="text-xs font-bold text-red-700"
              >
                Delete
              </button>
            </div>
          ))}
        </div>
      </section>

      {/* Events */}
      <section className="space-y-3">
        <h2 className="text-xl font-bold">Events ({events.length})</h2>
        <form onSubmit={addEvent} className="grid gap-3 border bg-white p-5 md:grid-cols-2">
          <input
            type="text"
            placeholder="Event title"
            value={evTitle}
            onChange={(e) => setEvTitle(e.target.value)}
            required
            className="border p-2 text-sm"
          />
          <input
            type="text"
            placeholder="Location"
            value={evLocation}
            onChange={(e) => setEvLocation(e.target.value)}
            required
            className="border p-2 text-sm"
          />
          <input
            type="datetime-local"
            value={evStarts}
            onChange={(e) => setEvStarts(e.target.value)}
            required
            className="border p-2 text-sm"
          />
          <input
            type="text"
            placeholder="Short description"
            value={evDesc}
            onChange={(e) => setEvDesc(e.target.value)}
            required
            className="border p-2 text-sm"
          />
          <div className="md:col-span-2">
            <button
              type="submit"
              className="bg-[var(--brand-red)] px-4 py-2 text-sm font-bold text-white"
            >
              Add Event
            </button>
          </div>
        </form>
        <div className="space-y-2">
          {events.map((ev) => (
            <div key={ev.id} className="flex items-center justify-between border bg-white p-3 text-sm">
              <div>
                <span className="font-bold">{ev.title}</span>
                <span className="ml-2 text-xs text-neutral-500">
                  {new Date(ev.starts_at).toLocaleString()} · {ev.location}
                </span>
              </div>
              <button
                type="button"
                onClick={() => deleteEvent(ev.id)}
                className="text-xs font-bold text-red-700"
              >
                Delete
              </button>
            </div>
          ))}
        </div>
      </section>
    </div>
  );
}
