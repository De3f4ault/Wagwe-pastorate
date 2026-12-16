import { createClient } from "@/lib/supabase/server";
import { GiveForm } from "@/components/public/GiveForm";

export default async function GivePage() {
  const supabase = await createClient();
  const { data: funds } = await supabase
    .schema("wagwe" as never)
    .from("funds" as never)
    .select("id, name, description")
    .eq("is_active", true)
    .order("name");

  return (
    <main className="mx-auto max-w-2xl px-4 py-12">
      <div className="border-b border-[var(--brand-border)] pb-4">
        <p className="text-xs font-semibold tracking-[0.2em] text-[var(--brand-burgundy)] uppercase">
          Stewardship &amp; Giving
        </p>
        <h1 className="mt-1 text-3xl font-bold text-[var(--brand-dark)]">
          Give to Wagwe Pastorate
        </h1>
        <p className="mt-2 text-sm text-neutral-600">
          Support the ministry securely via M-Pesa STK Push or bank transfer.
        </p>
      </div>

      <div className="mt-8">
        <GiveForm
          funds={
            (funds as { id: string; name: string; description: string | null }[] | null) ??
            []
          }
        />
      </div>

      <section className="mt-8 border border-[var(--brand-border)] bg-white p-6 text-sm text-neutral-700">
        <h2 className="text-base font-bold text-[var(--brand-dark)]">
          Manual &amp; Bank Transfer
        </h2>
        <p className="mt-1 leading-relaxed">
          If you give via bank transfer or cash, the pastorate admin will record
          and confirm your gift in the admin workspace.
        </p>
      </section>
    </main>
  );
}
