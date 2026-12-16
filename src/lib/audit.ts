import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/lib/types/database";

export async function logAudit(
  supabase: SupabaseClient<Database>,
  params: {
    action: string;
    targetTable: string;
    targetId?: string | null;
    metadata?: Record<string, unknown>;
    actorLabel?: string;
  }
) {
  const { error } = await supabase.schema("wagwe" as never).rpc(
    "log_audit" as never,
    {
      p_action: params.action,
      p_target_table: params.targetTable,
      p_target_id: params.targetId ?? null,
      p_metadata: params.metadata ?? {},
      p_actor_label: params.actorLabel ?? null,
    } as never
  );

  if (error) {
    console.error("Failed to write audit log:", error);
  }
}
