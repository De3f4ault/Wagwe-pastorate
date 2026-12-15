import { createClient } from "@/lib/supabase/server";
import { AdminDashboard } from "@/components/admin/AdminDashboard";
import { AdminContentSection } from "@/components/admin/AdminContentSection";

export default async function AdminPage() {
  const supabase = await createClient();

  const [
    { data: memberApps },
    { data: childRegs },
    { data: donations },
    { data: settings },
    { data: announcements },
    { data: events },
  ] = await Promise.all([
    supabase
      .schema("wagwe" as never)
      .from("member_applications" as never)
      .select("id, full_name, phone, email, status, created_at")
      .order("created_at", { ascending: false }),
    supabase
      .schema("wagwe" as never)
      .from("children_registrations" as never)
      .select("id, child_name, dob, guardian_name, guardian_phone, created_at")
      .order("created_at", { ascending: false }),
    supabase
      .schema("wagwe" as never)
      .from("donations" as never)
      .select(
        "id, amount, currency, method, status, mpesa_receipt_number, donor_name, donor_phone, created_at"
      )
      .order("created_at", { ascending: false }),
    supabase
      .schema("wagwe" as never)
      .from("site_settings" as never)
      .select("key, value"),
    supabase
      .schema("wagwe" as never)
      .from("announcements" as never)
      .select("id, title, body, is_pinned")
      .order("is_pinned", { ascending: false })
      .order("published_at", { ascending: false }),
    supabase
      .schema("wagwe" as never)
      .from("events" as never)
      .select("id, title, description, starts_at, location")
      .order("starts_at", { ascending: true }),
  ]);

  return (
    <main className="mx-auto max-w-5xl px-4 py-10 space-y-12">
      <AdminDashboard
        memberApps={(memberApps as never[]) ?? []}
        childRegs={(childRegs as never[]) ?? []}
        donations={(donations as never[]) ?? []}
      />
      <AdminContentSection
        settings={(settings as never[]) ?? []}
        announcements={(announcements as never[]) ?? []}
        events={(events as never[]) ?? []}
      />
    </main>
  );
}
