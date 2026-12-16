BEGIN;

ALTER TABLE wagwe.audit_log
  ADD COLUMN IF NOT EXISTS actor_label text;

CREATE OR REPLACE FUNCTION wagwe.log_audit(
  p_action text,
  p_target_table text,
  p_target_id text DEFAULT NULL,
  p_metadata jsonb DEFAULT '{}'::jsonb,
  p_actor_label text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = wagwe, public
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NOT NULL AND NOT wagwe.is_admin() THEN
    RAISE EXCEPTION 'Forbidden: admin role required';
  END IF;

  INSERT INTO wagwe.audit_log (actor_id, actor_label, action, target_table, target_id, metadata)
  VALUES (
    v_uid,
    COALESCE(p_actor_label, CASE WHEN v_uid IS NOT NULL THEN 'admin' ELSE 'system' END),
    p_action,
    p_target_table,
    p_target_id,
    COALESCE(p_metadata, '{}'::jsonb)
  );
END;
$$;

REVOKE ALL ON FUNCTION wagwe.log_audit(text, text, text, jsonb, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION wagwe.log_audit(text, text, text, jsonb, text) TO authenticated, service_role;

COMMIT;
