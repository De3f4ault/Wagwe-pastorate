import { NextResponse } from "next/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { childrenRegistrationSchema } from "@/services/welfare/schema";

const MAX_REGISTRATIONS_PER_PHONE = 5;
const WINDOW_MINUTES = 60;

export async function POST(request: Request) {
  const body = await request.json().catch(() => null);
  const parsed = childrenRegistrationSchema.safeParse(body);

  if (!parsed.success) {
    return NextResponse.json(
      { error: "Invalid request", details: parsed.error.flatten() },
      { status: 400 }
    );
  }

  const { childName, dob, guardianName, guardianPhone, notes } = parsed.data;
  const supabase = createAdminClient();
  const windowStart = new Date(Date.now() - WINDOW_MINUTES * 60 * 1000).toISOString();

  const { count, error: countError } = await supabase
    .schema("wagwe" as never)
    .from("children_registrations" as never)
    .select("id", { count: "exact", head: true })
    .eq("guardian_phone", guardianPhone)
    .gte("created_at", windowStart);

  if (countError) {
    console.error("Welfare registration rate limit check failed:", countError);
    return NextResponse.json({ error: "Unable to process request" }, { status: 500 });
  }

  if ((count ?? 0) >= MAX_REGISTRATIONS_PER_PHONE) {
    return NextResponse.json(
      { error: "Too many registrations from this phone number. Try again later." },
      { status: 429 }
    );
  }

  const { error: insertError } = await supabase
    .schema("wagwe" as never)
    .from("children_registrations" as never)
    .insert({
      child_name: childName,
      dob,
      guardian_name: guardianName,
      guardian_phone: guardianPhone,
      notes: notes ?? null,
    } as never);

  if (insertError) {
    console.error("Failed to insert children registration:", insertError);
    return NextResponse.json({ error: "Failed to submit registration" }, { status: 500 });
  }

  return NextResponse.json({ status: "submitted" }, { status: 201 });
}
