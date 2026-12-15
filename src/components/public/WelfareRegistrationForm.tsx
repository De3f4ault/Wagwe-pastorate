"use client";

import { useState } from "react";

export function WelfareRegistrationForm() {
  const [childName, setChildName] = useState("");
  const [dob, setDob] = useState("");
  const [guardianName, setGuardianName] = useState("");
  const [guardianPhone, setGuardianPhone] = useState("");
  const [notes, setNotes] = useState("");
  const [status, setStatus] = useState<"idle" | "submitting" | "done" | "error">("idle");
  const [errorMsg, setErrorMsg] = useState("");

  async function handleSubmit(e: React.FormEvent) {
    e.preventDefault();
    setStatus("submitting");
    setErrorMsg("");

    try {
      const res = await fetch("/api/welfare/register", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({
          childName,
          dob,
          guardianName,
          guardianPhone,
          notes: notes || undefined,
        }),
      });
      const data = (await res.json()) as { error?: string };
      if (!res.ok) {
        setStatus("error");
        setErrorMsg(data.error ?? "Failed to submit registration.");
        return;
      }
      setStatus("done");
      setChildName("");
      setDob("");
      setGuardianName("");
      setGuardianPhone("");
      setNotes("");
    } catch {
      setStatus("error");
      setErrorMsg("Network error. Please try again.");
    }
  }

  return (
    <form onSubmit={handleSubmit} className="space-y-4 border bg-white p-6">
      <div>
        <h2 className="text-xl font-bold">Children&apos;s Welfare Registration</h2>
        <p className="mt-1 text-xs text-neutral-600">
          This form collects the child&apos;s name, date of birth, and
          parent/guardian contact details for pastorate welfare care. All
          records are private and reviewed only by authorized pastorate admins.
        </p>
      </div>

      <div>
        <label className="block text-sm font-bold">Child&apos;s Full Name</label>
        <input
          type="text"
          value={childName}
          onChange={(e) => setChildName(e.target.value)}
          required
          className="mt-1 w-full border p-2.5"
        />
      </div>

      <div>
        <label className="block text-sm font-bold">Child&apos;s Date of Birth</label>
        <input
          type="date"
          value={dob}
          onChange={(e) => setDob(e.target.value)}
          required
          className="mt-1 w-full border p-2.5"
        />
      </div>

      <div>
        <label className="block text-sm font-bold">Parent / Guardian Name</label>
        <input
          type="text"
          value={guardianName}
          onChange={(e) => setGuardianName(e.target.value)}
          required
          className="mt-1 w-full border p-2.5"
        />
      </div>

      <div>
        <label className="block text-sm font-bold">Parent / Guardian Phone</label>
        <input
          type="tel"
          value={guardianPhone}
          onChange={(e) => setGuardianPhone(e.target.value)}
          placeholder="0712345678 or 254712345678"
          required
          className="mt-1 w-full border p-2.5"
        />
      </div>

      <div>
        <label className="block text-sm font-bold">
          Care / Welfare Notes{" "}
          <span className="font-normal text-neutral-500">(optional)</span>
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
          Registration received. An authorized pastorate admin will review it.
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
        className="w-full bg-[var(--brand-dark)] py-3 font-bold text-white disabled:opacity-60"
      >
        {status === "submitting" ? "Submitting..." : "Register Child"}
      </button>
    </form>
  );
}
