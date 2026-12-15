"use client";

import { useEffect, useState } from "react";

interface Fund {
  id: string;
  name: string;
  description: string | null;
}

type PaymentState =
  | { step: "idle" }
  | { step: "submitting" }
  | { step: "pending"; checkoutRequestId: string }
  | { step: "confirmed" }
  | { step: "failed"; message: string };

export function GiveForm({ funds }: { funds: Fund[] }) {
  const [fundId, setFundId] = useState(funds[0]?.id ?? "");
  const [amount, setAmount] = useState("500");
  const [phone, setPhone] = useState("2547");
  const [donorName, setDonorName] = useState("");
  const [state, setState] = useState<PaymentState>({ step: "idle" });

  useEffect(() => {
    if (state.step !== "pending") return;

    let cancelled = false;
    let attempts = 0;
    const maxAttempts = 24; // ~2 minutes at 5s intervals

    const timer = setInterval(async () => {
      attempts += 1;
      try {
        const res = await fetch(
          `/api/mpesa/status?checkoutRequestId=${encodeURIComponent(state.checkoutRequestId)}`
        );
        if (!res.ok) return;
        const data = (await res.json()) as { status?: string };

        if (cancelled) return;
        if (data.status === "confirmed") {
          setState({ step: "confirmed" });
        } else if (data.status === "failed") {
          setState({
            step: "failed",
            message: "Payment was cancelled or failed on your phone.",
          });
        } else if (attempts >= maxAttempts) {
          setState({
            step: "failed",
            message:
              "Timed out waiting for confirmation. If you completed the M-Pesa prompt, it will still be recorded.",
          });
        }
      } catch {
        // Ignore transient network errors while polling
      }
    }, 5000);

    return () => {
      cancelled = true;
      clearInterval(timer);
    };
  }, [state]);

  async function handleSubmit(e: React.FormEvent) {
    e.preventDefault();
    setState({ step: "submitting" });

    try {
      const res = await fetch("/api/mpesa/initiate", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          fundId,
          amount: Number(amount),
          phone: phone.trim(),
          donorName: donorName.trim() || undefined,
        }),
      });

      const data = (await res.json()) as {
        checkoutRequestId?: string;
        error?: string;
      };

      if (!res.ok || !data.checkoutRequestId) {
        setState({
          step: "failed",
          message: data.error ?? "Could not initiate M-Pesa payment.",
        });
        return;
      }

      setState({
        step: "pending",
        checkoutRequestId: data.checkoutRequestId,
      });
    } catch {
      setState({
        step: "failed",
        message: "Network error. Please try again.",
      });
    }
  }

  if (state.step === "confirmed") {
    return (
      <div className="border-2 border-green-700 bg-green-50 p-6">
        <h2 className="text-xl font-bold text-green-900">
          Thank you for your gift!
        </h2>
        <p className="mt-2 text-sm text-green-800">
          Your M-Pesa donation has been confirmed.
        </p>
        <button
          type="button"
          onClick={() => setState({ step: "idle" })}
          className="mt-4 bg-[var(--brand-red)] px-4 py-2 text-sm font-bold text-white"
        >
          Give Again
        </button>
      </div>
    );
  }

  return (
    <form onSubmit={handleSubmit} className="space-y-4 border bg-white p-6">
      <div>
        <label className="block text-sm font-bold">Fund</label>
        <select
          value={fundId}
          onChange={(e) => setFundId(e.target.value)}
          required
          className="mt-1 w-full border p-2.5"
        >
          {funds.map((f) => (
            <option key={f.id} value={f.id}>
              {f.name}
            </option>
          ))}
        </select>
      </div>

      <div>
        <label className="block text-sm font-bold">Amount (KES)</label>
        <input
          type="number"
          min={10}
          max={150000}
          value={amount}
          onChange={(e) => setAmount(e.target.value)}
          required
          className="mt-1 w-full border p-2.5"
        />
      </div>

      <div>
        <label className="block text-sm font-bold">
          M-Pesa Phone (2547XXXXXXXX)
        </label>
        <input
          type="tel"
          value={phone}
          onChange={(e) => setPhone(e.target.value)}
          placeholder="254712345678"
          required
          className="mt-1 w-full border p-2.5"
        />
      </div>

      <div>
        <label className="block text-sm font-bold">
          Your Name <span className="font-normal text-neutral-500">(optional)</span>
        </label>
        <input
          type="text"
          value={donorName}
          onChange={(e) => setDonorName(e.target.value)}
          className="mt-1 w-full border p-2.5"
        />
      </div>

      {state.step === "pending" && (
        <div className="border border-amber-500 bg-amber-50 p-3 text-sm text-amber-900">
          <strong>Check your phone:</strong> Enter your M-Pesa PIN to complete
          the payment. Waiting for confirmation...
        </div>
      )}

      {state.step === "failed" && (
        <div className="border border-red-600 bg-red-50 p-3 text-sm text-red-900">
          {state.message}
        </div>
      )}

      <button
        type="submit"
        disabled={state.step === "submitting" || state.step === "pending"}
        className="w-full bg-[var(--brand-red)] py-3 font-bold text-white disabled:opacity-60"
      >
        {state.step === "submitting"
          ? "Sending M-Pesa Prompt..."
          : state.step === "pending"
            ? "Waiting for M-Pesa..."
            : "Give via M-Pesa"}
      </button>
    </form>
  );
}
