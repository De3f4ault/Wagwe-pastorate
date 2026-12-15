import { NextResponse } from "next/server";
import { createAdminClient } from "@/lib/supabase/admin";

export async function GET(request: Request) {
  const { searchParams } = new URL(request.url);
  const checkoutRequestId = searchParams.get("checkoutRequestId");

  if (!checkoutRequestId) {
    return NextResponse.json(
      { error: "Missing checkoutRequestId" },
      { status: 400 }
    );
  }

  const supabase = createAdminClient();
  const { data, error } = await supabase
    .schema("wagwe" as never)
    .from("donations" as never)
    .select("status")
    .eq("mpesa_checkout_request_id", checkoutRequestId)
    .maybeSingle();

  if (error) {
    console.error("Failed to check donation status:", error);
    return NextResponse.json(
      { error: "Failed to check status" },
      { status: 500 }
    );
  }

  if (!data) {
    return NextResponse.json({ status: "pending" });
  }

  return NextResponse.json({ status: (data as { status: string }).status });
}
