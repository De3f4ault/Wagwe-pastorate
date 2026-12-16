import { NextResponse } from "next/server";
import { createAdminClient } from "@/lib/supabase/admin";
import { logAudit } from "@/lib/audit";
import { initiateMpesaSchema } from "@/services/donations/schema";

const MAX_RECENT_PER_PHONE = 3;
const RATE_LIMIT_WINDOW_MINUTES = 15;

async function getDarajaAccessToken(): Promise<string> {
  const key = process.env.MPESA_CONSUMER_KEY;
  const secret = process.env.MPESA_CONSUMER_SECRET;
  const baseUrl =
    process.env.MPESA_BASE_URL ?? "https://sandbox.safaricom.co.ke";

  if (!key || !secret) {
    throw new Error("Missing MPESA_CONSUMER_KEY or MPESA_CONSUMER_SECRET");
  }

  const auth = Buffer.from(`${key}:${secret}`).toString("base64");
  const res = await fetch(
    `${baseUrl}/oauth/v1/generate?grant_type=client_credentials`,
    { headers: { Authorization: `Basic ${auth}` } }
  );

  if (!res.ok) {
    throw new Error(`Daraja OAuth failed: ${res.status}`);
  }

  const data = (await res.json()) as { access_token: string };
  return data.access_token;
}

function formatMpesaTimestamp(date = new Date()): string {
  const pad = (n: number) => String(n).padStart(2, "0");
  return (
    date.getFullYear().toString() +
    pad(date.getMonth() + 1) +
    pad(date.getDate()) +
    pad(date.getHours()) +
    pad(date.getMinutes()) +
    pad(date.getSeconds())
  );
}

export async function POST(request: Request) {
  const body = await request.json().catch(() => null);
  const parsed = initiateMpesaSchema.safeParse(body);

  if (!parsed.success) {
    return NextResponse.json(
      { error: "Invalid request", details: parsed.error.flatten() },
      { status: 400 }
    );
  }

  const { fundId, amount, phone, donorName } = parsed.data;
  const supabase = createAdminClient();

  // Phone-based rate limit: max N attempts per phone in the last 15 minutes
  const windowStart = new Date(
    Date.now() - RATE_LIMIT_WINDOW_MINUTES * 60 * 1000
  ).toISOString();

  // Note: using .schema("wagwe") until wagwe types are generated in database.ts
  const { count, error: countError } = await supabase
    .schema("wagwe" as never)
    .from("donations" as never)
    .select("id", { count: "exact", head: true })
    .eq("donor_phone", phone)
    .gte("created_at", windowStart);

  if (countError) {
    console.error("Rate limit check failed:", countError);
    return NextResponse.json(
      { error: "Unable to process request" },
      { status: 500 }
    );
  }

  if ((count ?? 0) >= MAX_RECENT_PER_PHONE) {
    return NextResponse.json(
      { error: "Too many payment requests for this phone number. Try again later." },
      { status: 429 }
    );
  }

  // Call Safaricom STK Push first so we only insert a pending row with a real CheckoutRequestID
  const shortcode = process.env.MPESA_SHORTCODE;
  const passkey = process.env.MPESA_PASSKEY;
  const callbackUrl = process.env.MPESA_CALLBACK_URL;
  const baseUrl =
    process.env.MPESA_BASE_URL ?? "https://sandbox.safaricom.co.ke";

  if (!shortcode || !passkey || !callbackUrl) {
    return NextResponse.json(
      { error: "M-Pesa is not configured on this server" },
      { status: 500 }
    );
  }

  const timestamp = formatMpesaTimestamp();
  const password = Buffer.from(`${shortcode}${passkey}${timestamp}`).toString(
    "base64"
  );

  const accessToken = await getDarajaAccessToken();
  const stkRes = await fetch(`${baseUrl}/mpesa/stkpush/v1/processrequest`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${accessToken}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      BusinessShortCode: shortcode,
      Password: password,
      Timestamp: timestamp,
      TransactionType: "CustomerPayBillOnline",
      Amount: amount,
      PartyA: phone,
      PartyB: shortcode,
      PhoneNumber: phone,
      CallBackURL: callbackUrl,
      AccountReference: "WagwePastorate",
      TransactionDesc: "Pastorate Giving",
    }),
  });

  if (!stkRes.ok) {
    const errText = await stkRes.text().catch(() => "");
    console.error("Safaricom STK Push failed:", stkRes.status, errText);
    return NextResponse.json(
      { error: "Failed to initiate M-Pesa payment" },
      { status: 502 }
    );
  }

  const stkData = (await stkRes.json()) as {
    CheckoutRequestID?: string;
    ResponseCode?: string;
  };

  if (!stkData.CheckoutRequestID || stkData.ResponseCode !== "0") {
    return NextResponse.json(
      { error: "M-Pesa request was not accepted" },
      { status: 502 }
    );
  }

  // Insert pending donation with Safaricom's CheckoutRequestID
  const { error: insertError } = await supabase
    .schema("wagwe" as never)
    .from("donations" as never)
    .insert({
      fund_id: fundId,
      amount,
      currency: "KES",
      method: "mpesa",
      status: "pending",
      mpesa_checkout_request_id: stkData.CheckoutRequestID,
      donor_name: donorName ?? null,
      donor_phone: phone,
    } as never);

  if (insertError) {
    console.error("Failed to record pending donation:", insertError);
    await logAudit(supabase, {
      action: "donation.stk_insert_failed",
      targetTable: "donations",
      targetId: stkData.CheckoutRequestID,
      metadata: { amount, phone, error: insertError.message },
      actorLabel: "system:mpesa-initiate",
    });
    return NextResponse.json(
      { error: "Payment initiated but failed to record locally" },
      { status: 500 }
    );
  }

  return NextResponse.json(
    {
      status: "pending",
      checkoutRequestId: stkData.CheckoutRequestID,
    },
    { status: 202 }
  );
}
