import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";

export default async function AdminLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    redirect("/login");
  }

  const { data: isAdmin, error } = await supabase
    .schema("wagwe" as never)
    .rpc("is_admin" as never);

  if (error || !isAdmin) {
    redirect("/");
  }

  return <div className="min-h-screen">{children}</div>;
}
