"use client";

import { useState } from "react";

export function MemberApplicationForm() {
  const [fullName, setFullName] = useState("");
  const [phone, setPhone] = useState("");
  const [email, setEmail] = useState("");
  const [notes, setNotes] = useState("");
  const [status, setStatus] = useState<"idle" | "submitting" | "done" | "error">("idle");
  const [errorMsg, setErrorMsg] = useState("");

  async function handleSubmit(e: React.FormEvent) {
    e.preventDefault();
    setStatus("submitting");
    setErrorMsg("");

    try {
      const res = await fetch("/api/members/apply", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          fullName,
          phone,
          email: email || undefined,
          notes: notes || undefined,
        }),
      });
      const data = (await res.json()) as { error?: string };
      if (!res.ok) {
        setStatus("error");
        setErrorMsg(data.error ?? "Failed to submit application.");
        return;
      }
      setStatus("done");
      setFullName("");
      setPhone("");
      setEmail("");
      setNotes("");
    } catch {
      setStatus("error");
      setErrorMsg("Network error. Please try again.");
    }
  }

  return (
    <form onSubmit={handleSubmit} className="space-y-4 border bg-white p-6">
      <h2 className="text-xl font-bold">Member Application</h2>

      <div>
        <label className="block text-sm font-bold">Full Name</label>
        <input
          type="text"
          value={fullName}
          onChange={(e) => setFullName(e.target.value)}
          required
          className="mt-1 w-full border p-2.5"
        />
      </div>

      <div>
        <label className="block text-sm font-bold">Phone Number</label>
        <input
          type="tel"
          value={phone}
          onChange={(e) => setPhone(e.target.value)}
          placeholder="0712345678 or 254712345678"
          required
          className="mt-1 w-full border p-2.5"
        />
      </div>

      <div>
        <label className="block text-sm font-bold">
          Email <span className="font-normal text-neutral-500">(optional)</span>
        </label>
        <input
          type="email"
          value={email}
          onChange={(e) => setEmail(e.target.value)}
          className="mt-1 w-full border p-2.5"
        />
      </div>

      <div>
        <label className="block text-sm font-bold">
          Notes <span className="font-normal text-neutral-500">(optional)</span>
        </label>
        <textarea
          value={notes}
          onChange={(e) => setNotes(e.target.value)}
          rows={3}
          className="mt-1 w-full border p-2.5"
        />
      </div>

      {status === "done" && (
        <div className="border border-green-700 bg-green-50 p-3 text-sm text-green-900">
          Application submitted. A pastorate admin will review it shortly.
        </div>
      )}

      {status === "error" && (
        <div className="border border-red-600 bg-red-50 p-3 text-sm text-red-900">
          {errorMsg}
        </div>
      )}

      <button
        type="submit"
        disabled={status === "submitting"}
        className="w-full bg-[var(--brand-red)] py-3 font-bold text-white disabled:opacity-60"
      >
        {status === "submitting" ? "Submitting..." : "Submit Member Application"}
      </button>
    </form>
  );
}
