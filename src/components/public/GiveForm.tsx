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
    const maxAttempts = 24;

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
      <div className="border-t-4 border-green-700 border bg-white p-6">
        <h2 className="text-xl font-bold text-green-900">
          Thank you for your gift
        </h2>
        <p className="mt-2 text-sm text-neutral-700">
          Your M-Pesa donation has been confirmed and recorded.
        </p>
        <button
          type="button"
          onClick={() => setState({ step: "idle" })}
          className="mt-5 bg-[var(--brand-burgundy)] px-5 py-2.5 text-sm font-bold text-white"
        >
          Give Again
        </button>
      </div>
    );
  }

  return (
    <form
      onSubmit={handleSubmit}
      className="space-y-5 border border-[var(--brand-border)] border-t-4 border-t-[var(--brand-burgundy)] bg-white p-6 md:p-8"
    >
      <div>
        <label className="block text-xs font-bold tracking-wider text-neutral-700 uppercase">
          Designated Fund
        </label>
        <select
          value={fundId}
          onChange={(e) => setFundId(e.target.value)}
          required
          className="mt-1.5 w-full border border-[var(--brand-border)] bg-white p-2.5 text-sm"
        >
          {funds.map((f) => (
            <option key={f.id} value={f.id}>
              {f.name}
            </option>
          ))}
        </select>
      </div>

      <div>
        <label className="block text-xs font-bold tracking-wider text-neutral-700 uppercase">
          Amount (KES)
        </label>
        <input
          type="number"
          min={10}
          max={150000}
          value={amount}
          onChange={(e) => setAmount(e.target.value)}
          required
          className="mt-1.5 w-full border border-[var(--brand-border)] p-2.5 text-sm"
        />
      </div>

      <div>
        <label className="block text-xs font-bold tracking-wider text-neutral-700 uppercase">
          M-Pesa Phone (2547XXXXXXXX)
        </label>
        <input
          type="tel"
          value={phone}
          onChange={(e) => setPhone(e.target.value)}
          placeholder="254712345678"
          required
          className="mt-1.5 w-full border border-[var(--brand-border)] p-2.5 text-sm"
        />
      </div>

      <div>
        <label className="block text-xs font-bold tracking-wider text-neutral-700 uppercase">
          Your Name{" "}
          <span className="font-normal normal-case text-neutral-500">
            (optional)
          </span>
        </label>
        <input
          type="text"
          value={donorName}
          onChange={(e) => setDonorName(e.target.value)}
          className="mt-1.5 w-full border border-[var(--brand-border)] p-2.5 text-sm"
        />
      </div>

      {state.step === "pending" && (
        <div className="border-l-4 border-[var(--brand-gold)] bg-[#fdfaf3] p-4 text-sm text-neutral-800">
          <strong>Check your phone:</strong> Enter your M-Pesa PIN to complete
          the payment. Waiting for confirmation...
        </div>
      )}

      {state.step === "failed" && (
        <div className="border-l-4 border-red-700 bg-red-50 p-4 text-sm text-red-900">
          <p className="font-semibold">{state.message}</p>
          <p className="mt-1 text-xs text-red-800">
            Your details are still filled in above—click{" "}
            <strong>Retry M-Pesa Payment</strong> below to send a new prompt.
          </p>
        </div>
      )}

      <button
        type="submit"
        disabled={state.step === "submitting" || state.step === "pending"}
        className="w-full bg-[var(--brand-burgundy)] py-3 text-sm font-bold tracking-wide text-white uppercase hover:bg-[var(--brand-burgundy-dark)] disabled:opacity-60"
      >
        {state.step === "submitting"
          ? "Sending M-Pesa Prompt..."
          : state.step === "pending"
            ? "Waiting for M-Pesa..."
            : state.step === "failed"
              ? "Retry M-Pesa Payment"
              : "Give via M-Pesa"}
      </button>
    </form>
  );
}
