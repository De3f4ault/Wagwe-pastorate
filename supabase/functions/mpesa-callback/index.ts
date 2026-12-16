import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

interface StkCallbackItem {
  Name: string;
  Value?: string | number;
}

interface StkCallbackPayload {
  Body?: {
    stkCallback?: {
      MerchantRequestID?: string;
      CheckoutRequestID?: string;
      ResultCode?: number;
      ResultDesc?: string;
      CallbackMetadata?: {
        Item?: StkCallbackItem[];
      };
    };
  };
}

const OK_RESPONSE = () =>
  new Response(JSON.stringify({ ResultCode: 0, ResultDesc: "Accepted" }), {
    status: 200,
    headers: { "Content-Type": "application/json" },
  });

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") {
    return new Response("Method Not Allowed", { status: 405 });
  }

  // Optional callback URL secret check (set MPESA_CALLBACK_SECRET in Supabase Edge Function secrets)
  const expectedSecret = Deno.env.get("MPESA_CALLBACK_SECRET");
  if (expectedSecret) {
    const url = new URL(req.url);
    if (url.searchParams.get("token") !== expectedSecret) {
      return new Response("Forbidden", { status: 403 });
    }
  }

  const payload = (await req.json().catch(() => null)) as StkCallbackPayload | null;
  const stk = payload?.Body?.stkCallback;
  const checkoutRequestId = stk?.CheckoutRequestID;

  if (!stk || !checkoutRequestId || typeof stk.ResultCode !== "number") {
    return new Response("Bad Request", { status: 400 });
  }

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseUrl || !serviceRoleKey) {
    console.error("Missing SUPABASE_URL or SUPABASE_SERVICE_ROLE_KEY");
    return new Response("Server Configuration Error", { status: 500 });
  }

  const supabase = createClient(supabaseUrl, serviceRoleKey, {
    db: { schema: "wagwe" },
    auth: { autoRefreshToken: false, persistSession: false },
  });

  if (stk.ResultCode !== 0) {
    const { error } = await supabase
      .from("donations")
      .update({ status: "failed" })
      .eq("mpesa_checkout_request_id", checkoutRequestId)
      .eq("status", "pending");

    if (error) {
      console.error("Failed to mark donation failed:", error);
    } else {
      await supabase.rpc("log_audit", {
        p_action: "donation.mpesa_failed",
        p_target_table: "donations",
        p_target_id: checkoutRequestId,
        p_metadata: { result_code: stk.ResultCode, result_desc: stk.ResultDesc ?? null },
        p_actor_label: "system:mpesa-callback",
      });
    }
    return OK_RESPONSE();
  }

  const items = stk.CallbackMetadata?.Item ?? [];
  const receiptItem = items.find((i) => i.Name === "MpesaReceiptNumber");
  const receiptNumber = receiptItem?.Value ? String(receiptItem.Value) : null;

  if (!receiptNumber) {
    console.error("Missing MpesaReceiptNumber for CheckoutRequestID:", checkoutRequestId);
    return OK_RESPONSE();
  }

  // Atomic write-then-check: only transitions 'pending' -> 'confirmed'.
  // UNIQUE constraint on mpesa_receipt_number (23505) guards against concurrent duplicate deliveries.
  const { data, error } = await supabase
    .from("donations")
    .update({
      status: "confirmed",
      mpesa_receipt_number: receiptNumber,
    })
    .eq("mpesa_checkout_request_id", checkoutRequestId)
    .eq("status", "pending")
    .select("id");

  if (error) {
    if (error.code === "23505") {
      // Duplicate webhook delivery; already processed
      return OK_RESPONSE();
    }
    console.error("Error updating donation:", error);
    return new Response("Internal Server Error", { status: 500 });
  }

  if (!data || data.length === 0) {
    console.warn(
      "Callback ignored: no pending donation found for CheckoutRequestID:",
      checkoutRequestId
    );
  } else {
    await supabase.rpc("log_audit", {
      p_action: "donation.mpesa_confirmed",
      p_target_table: "donations",
      p_target_id: String((data[0] as { id: string }).id),
      p_metadata: { checkout_request_id: checkoutRequestId, receipt_number: receiptNumber },
      p_actor_label: "system:mpesa-callback",
    });
  }

  return OK_RESPONSE();
});
