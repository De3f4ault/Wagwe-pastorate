"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import { createClient } from "@/lib/supabase/client";
import { logAudit } from "@/lib/audit";

interface MemberApp {
  id: string;
  full_name: string;
  phone: string;
  email: string | null;
  status: string;
  created_at: string;
}

interface ChildReg {
  id: string;
  child_name: string;
  dob: string;
  guardian_name: string;
  guardian_phone: string;
  created_at: string;
}

interface Donation {
  id: string;
  amount: number;
  currency: string;
  method: string;
  status: string;
  mpesa_receipt_number: string | null;
  donor_name: string | null;
  donor_phone: string | null;
  created_at: string;
}

export function AdminDashboard({
  memberApps,
  childRegs,
  donations,
}: {
  memberApps: MemberApp[];
  childRegs: ChildReg[];
  donations: Donation[];
}) {
  const router = useRouter();
  const [busyId, setBusyId] = useState<string | null>(null);

  async function updateMemberStatus(id: string, status: "approved" | "rejected") {
    setBusyId(id);
    const supabase = createClient();
    await supabase
      .schema("wagwe" as never)
      .from("member_applications" as never)
      .update({ status } as never)
      .eq("id", id);
    await logAudit(supabase, {
      action: `member_application.${status}`,
      targetTable: "member_applications",
      targetId: id,
    });
    setBusyId(null);
    router.refresh();
  }

  async function confirmManualDonation(id: string) {
    setBusyId(id);
    const supabase = createClient();
    await supabase
      .schema("wagwe" as never)
      .from("donations" as never)
      .update({ status: "confirmed" } as never)
      .eq("id", id);
    await logAudit(supabase, {
      action: "donation.manual_confirmed",
      targetTable: "donations",
      targetId: id,
    });
    setBusyId(null);
    router.refresh();
  }

  async function handleSignOut() {
    const supabase = createClient();
    await supabase.auth.signOut();
    router.push("/login");
    router.refresh();
  }

  return (
    <div className="space-y-10">
      <div className="flex items-center justify-between border-b pb-4">
        <div>
          <h1 className="text-3xl font-extrabold">Admin Workspace</h1>
          <p className="text-sm text-neutral-600">
            Submissions review &amp; donation reconciliation
          </p>
        </div>
        <button
          type="button"
          onClick={handleSignOut}
          className="border px-4 py-2 text-sm font-bold"
        >
          Sign Out
        </button>
      </div>

      {/* 1. Member Applications */}
      <section className="space-y-3">
        <h2 className="text-xl font-bold">
          Member Applications ({memberApps.length})
        </h2>
        <div className="overflow-x-auto border bg-white">
          <table className="w-full text-left text-sm">
            <thead className="border-b bg-neutral-50">
              <tr>
                <th className="p-3">Name</th>
                <th className="p-3">Phone</th>
                <th className="p-3">Status</th>
                <th className="p-3">Actions</th>
              </tr>
            </thead>
            <tbody>
              {memberApps.map((m) => (
                <tr key={m.id} className="border-b last:border-0">
                  <td className="p-3 font-medium">{m.full_name}</td>
                  <td className="p-3">{m.phone}</td>
                  <td className="p-3 uppercase">{m.status}</td>
                  <td className="p-3 space-x-2">
                    <button
                      type="button"
                      disabled={busyId === m.id || m.status === "approved"}
                      onClick={() => updateMemberStatus(m.id, "approved")}
                      className="bg-green-700 px-2.5 py-1 text-xs font-bold text-white disabled:opacity-40"
                    >
                      Approve
                    </button>
                    <button
                      type="button"
                      disabled={busyId === m.id || m.status === "rejected"}
                      onClick={() => updateMemberStatus(m.id, "rejected")}
                      className="bg-red-700 px-2.5 py-1 text-xs font-bold text-white disabled:opacity-40"
                    >
                      Reject
                    </button>
                  </td>
                </tr>
              ))}
              {memberApps.length === 0 && (
                <tr>
                  <td colSpan={4} className="p-4 text-neutral-500">
                    No member applications yet.
                  </td>
                </tr>
              )}
            </tbody>
          </table>
        </div>
      </section>

      {/* 2. Children's Welfare Registrations */}
      <section className="space-y-3">
        <h2 className="text-xl font-bold">
          Children&apos;s Welfare Registrations ({childRegs.length})
        </h2>
        <div className="overflow-x-auto border bg-white">
          <table className="w-full text-left text-sm">
            <thead className="border-b bg-neutral-50">
              <tr>
                <th className="p-3">Child Name</th>
                <th className="p-3">DOB</th>
                <th className="p-3">Guardian</th>
                <th className="p-3">Guardian Phone</th>
              </tr>
            </thead>
            <tbody>
              {childRegs.map((c) => (
                <tr key={c.id} className="border-b last:border-0">
                  <td className="p-3 font-medium">{c.child_name}</td>
                  <td className="p-3">{c.dob}</td>
                  <td className="p-3">{c.guardian_name}</td>
                  <td className="p-3">{c.guardian_phone}</td>
                </tr>
              ))}
              {childRegs.length === 0 && (
                <tr>
                  <td colSpan={4} className="p-4 text-neutral-500">
                    No welfare registrations yet.
                  </td>
                </tr>
              )}
            </tbody>
          </table>
        </div>
      </section>

      {/* 3. Donations Reconciliation */}
      <section className="space-y-3">
        <h2 className="text-xl font-bold">
          Donations Reconciliation ({donations.length})
        </h2>
        <div className="overflow-x-auto border bg-white">
          <table className="w-full text-left text-sm">
            <thead className="border-b bg-neutral-50">
              <tr>
                <th className="p-3">Amount</th>
                <th className="p-3">Method</th>
                <th className="p-3">Status</th>
                <th className="p-3">Receipt / Phone</th>
                <th className="p-3">Action</th>
              </tr>
            </thead>
            <tbody>
              {donations.map((d) => (
                <tr key={d.id} className="border-b last:border-0">
                  <td className="p-3 font-medium">
                    {d.currency} {d.amount}
                  </td>
                  <td className="p-3 uppercase">{d.method}</td>
                  <td className="p-3 uppercase">{d.status}</td>
                  <td className="p-3">
                    {d.mpesa_receipt_number ?? d.donor_phone ?? "—"}
                  </td>
                  <td className="p-3">
                    {d.method !== "mpesa" && d.status === "pending" && (
                      <button
                        type="button"
                        disabled={busyId === d.id}
                        onClick={() => confirmManualDonation(d.id)}
                        className="bg-green-700 px-2.5 py-1 text-xs font-bold text-white disabled:opacity-40"
                      >
                        Confirm
                      </button>
                    )}
                  </td>
                </tr>
              ))}
              {donations.length === 0 && (
                <tr>
                  <td colSpan={5} className="p-4 text-neutral-500">
                    No donations recorded yet.
                  </td>
                </tr>
              )}
            </tbody>
          </table>
        </div>
      </section>
    </div>
  );
}
