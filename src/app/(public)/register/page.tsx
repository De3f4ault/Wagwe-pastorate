import { MemberApplicationForm } from "@/components/public/MemberApplicationForm";
import { WelfareRegistrationForm } from "@/components/public/WelfareRegistrationForm";

export default function RegisterPage() {
  return (
    <main className="mx-auto max-w-3xl px-4 py-12">
      <h1 className="text-3xl font-extrabold">Register</h1>
      <p className="mt-2 text-neutral-600">
        Apply for pastorate membership or register a child for the
        children&apos;s welfare program.
      </p>

      <div className="mt-8 grid gap-8 md:grid-cols-2">
        <MemberApplicationForm />
        <WelfareRegistrationForm />
      </div>
    </main>
  );
}
