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
      <h1 className="text-3xl font-extrabold">Give</h1>
      <p className="mt-2 text-neutral-600">
        Support the pastorate via M-Pesa STK Push or bank transfer.
      </p>

      <div className="mt-6">
        <GiveForm
          funds={
            (funds as { id: string; name: string; description: string | null }[] | null) ??
            []
          }
        />
      </div>

      <section className="mt-8 border bg-white p-6 text-sm text-neutral-700">
        <h2 className="text-base font-bold text-neutral-900">
          Manual / Bank Transfer
        </h2>
        <p className="mt-1">
          If you give via bank transfer or cash, the pastorate admin will record
          and confirm your gift in the admin workspace.
        </p>
      </section>
    </main>
  );
}
