import { NextResponse } from "next/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { memberApplicationSchema } from "@/services/members/schema";

const MAX_APPLICATIONS_PER_PHONE = 2;
const WINDOW_MINUTES = 60;

export async function POST(request: Request) {
  const body = await request.json().catch(() => null);
  const parsed = memberApplicationSchema.safeParse(body);

  if (!parsed.success) {
    return NextResponse.json(
      { error: "Invalid request", details: parsed.error.flatten() },
      { status: 400 }
    );
  }

  const { fullName, phone, email, notes } = parsed.data;
  const supabase = createAdminClient();
  const windowStart = new Date(Date.now() - WINDOW_MINUTES * 60 * 1000).toISOString();

  const { count, error: countError } = await supabase
    .schema("wagwe" as never)
    .from("member_applications" as never)
    .select("id", { count: "exact", head: true })
    .eq("phone", phone)
    .gte("created_at", windowStart);

  if (countError) {
    console.error("Member application rate limit check failed:", countError);
    return NextResponse.json({ error: "Unable to process request" }, { status: 500 });
  }

  if ((count ?? 0) >= MAX_APPLICATIONS_PER_PHONE) {
    return NextResponse.json(
      { error: "Too many applications from this phone number. Try again later." },
      { status: 429 }
    );
  }

  const { error: insertError } = await supabase
    .schema("wagwe" as never)
    .from("member_applications" as never)
    .insert({
      full_name: fullName,
      phone,
      email: email || null,
      notes: notes ?? null,
    } as never);

  if (insertError) {
    console.error("Failed to insert member application:", insertError);
    return NextResponse.json({ error: "Failed to submit application" }, { status: 500 });
  }

  return NextResponse.json({ status: "submitted" }, { status: 201 });
}
