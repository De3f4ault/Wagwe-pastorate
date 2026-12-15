-- =============================================================================
-- THE WAGWE PASTORATE — v1 Production Schema
-- supabase/migrations/0001_wagwe_v1.sql
--
-- Decisions locked:
--   1. profiles: Admin accounts created manually in Supabase Auth + SQL insert (no trigger).
--   2. site_settings: Seeded via SQL below; admin-editable via UPDATE RLS.
--   3. Public forms (donations, member_applications, children_registrations):
--      NO anon INSERT policies. All public writes go through /api/* using service_role.
--   4. audit_log: Append-only. No UPDATE/DELETE grants for any role (not even admin).
-- =============================================================================

BEGIN;

CREATE SCHEMA IF NOT EXISTS wagwe;

-- -----------------------------------------------------------------------------
-- 1. Identity & Access (Manual admin accounts for v1)
-- -----------------------------------------------------------------------------
CREATE TABLE wagwe.profiles (
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  role text NOT NULL CHECK (role IN ('member', 'admin')),
  full_name text NOT NULL,
  phone text,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION wagwe.is_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = wagwe, public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM wagwe.profiles
    WHERE id = auth.uid() AND role = 'admin'
  );
$$;

ALTER TABLE wagwe.profiles ENABLE ROW LEVEL SECURITY;

CREATE POLICY profiles_select_own_or_admin ON wagwe.profiles
  FOR SELECT TO authenticated
  USING (id = auth.uid() OR wagwe.is_admin());

-- -----------------------------------------------------------------------------
-- 2. Public Content (Public SELECT, Admin write)
-- -----------------------------------------------------------------------------
CREATE TABLE wagwe.site_settings (
  key text PRIMARY KEY,
  value text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO wagwe.site_settings (key, value) VALUES
  ('brand', 'WAGWE PASTORATE'),
  ('service_time', 'Sundays at 9:00 AM & 11:00 AM'),
  ('motto', 'Rooted in Christ, Serving the Community')
ON CONFLICT (key) DO NOTHING;

ALTER TABLE wagwe.site_settings ENABLE ROW LEVEL SECURITY;

CREATE POLICY site_settings_public_read ON wagwe.site_settings
  FOR SELECT TO anon, authenticated
  USING (true);

CREATE POLICY site_settings_admin_update ON wagwe.site_settings
  FOR UPDATE TO authenticated
  USING (wagwe.is_admin())
  WITH CHECK (wagwe.is_admin());

CREATE TABLE wagwe.announcements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL,
  body text NOT NULL,
  is_pinned boolean NOT NULL DEFAULT false,
  published_at timestamptz NOT NULL DEFAULT now(),
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE wagwe.announcements ENABLE ROW LEVEL SECURITY;

CREATE POLICY announcements_public_read ON wagwe.announcements
  FOR SELECT TO anon, authenticated
  USING (true);

CREATE POLICY announcements_admin_all ON wagwe.announcements
  FOR ALL TO authenticated
  USING (wagwe.is_admin())
  WITH CHECK (wagwe.is_admin());

CREATE TABLE wagwe.events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL,
  description text NOT NULL,
  starts_at timestamptz NOT NULL,
  ends_at timestamptz,
  location text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE wagwe.events ENABLE ROW LEVEL SECURITY;

CREATE POLICY events_public_read ON wagwe.events
  FOR SELECT TO anon, authenticated
  USING (true);

CREATE POLICY events_admin_all ON wagwe.events
  FOR ALL TO authenticated
  USING (wagwe.is_admin())
  WITH CHECK (wagwe.is_admin());

-- -----------------------------------------------------------------------------
-- 3. Giving / Donations (M-Pesa + Manual/Bank)
-- -----------------------------------------------------------------------------
CREATE TABLE wagwe.funds (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL UNIQUE,
  description text,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO wagwe.funds (name, description) VALUES
  ('Tithe & General Offering', 'General ministry and pastorate operations'),
  ('Children Welfare', 'Support for children welfare and outreach')
ON CONFLICT (name) DO NOTHING;

ALTER TABLE wagwe.funds ENABLE ROW LEVEL SECURITY;

CREATE POLICY funds_public_read ON wagwe.funds
  FOR SELECT TO anon, authenticated
  USING (is_active = true OR wagwe.is_admin());

CREATE POLICY funds_admin_all ON wagwe.funds
  FOR ALL TO authenticated
  USING (wagwe.is_admin())
  WITH CHECK (wagwe.is_admin());

CREATE TABLE wagwe.donations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  fund_id uuid NOT NULL REFERENCES wagwe.funds(id),
  amount integer NOT NULL CHECK (amount > 0),
  currency text NOT NULL DEFAULT 'KES',
  method text NOT NULL CHECK (method IN ('mpesa', 'bank', 'manual')),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed', 'failed')),
  mpesa_checkout_request_id text UNIQUE,
  mpesa_receipt_number text UNIQUE,
  donor_name text,
  donor_phone text,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE wagwe.donations ENABLE ROW LEVEL SECURITY;

-- No anon INSERT/SELECT. Admin can read and record/confirm manual/bank donations.
CREATE POLICY donations_admin_select ON wagwe.donations
  FOR SELECT TO authenticated
  USING (wagwe.is_admin());

CREATE POLICY donations_admin_insert ON wagwe.donations
  FOR INSERT TO authenticated
  WITH CHECK (wagwe.is_admin() AND method IN ('bank', 'manual'));

CREATE POLICY donations_admin_update ON wagwe.donations
  FOR UPDATE TO authenticated
  USING (wagwe.is_admin())
  WITH CHECK (wagwe.is_admin());

-- -----------------------------------------------------------------------------
-- 4. Community Submissions (Routed via /api/* with service_role; Admin read/manage)
-- -----------------------------------------------------------------------------
CREATE TABLE wagwe.member_applications (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  full_name text NOT NULL,
  phone text NOT NULL,
  email text,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  notes text,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE wagwe.member_applications ENABLE ROW LEVEL SECURITY;

CREATE POLICY member_apps_admin_select ON wagwe.member_applications
  FOR SELECT TO authenticated
  USING (wagwe.is_admin());

CREATE POLICY member_apps_admin_update ON wagwe.member_applications
  FOR UPDATE TO authenticated
  USING (wagwe.is_admin())
  WITH CHECK (wagwe.is_admin());

CREATE TABLE wagwe.children_registrations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  child_name text NOT NULL,
  dob date NOT NULL,
  guardian_name text NOT NULL,
  guardian_phone text NOT NULL,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE wagwe.children_registrations ENABLE ROW LEVEL SECURITY;

CREATE POLICY children_reg_admin_select ON wagwe.children_registrations
  FOR SELECT TO authenticated
  USING (wagwe.is_admin());

CREATE POLICY children_reg_admin_update ON wagwe.children_registrations
  FOR UPDATE TO authenticated
  USING (wagwe.is_admin())
  WITH CHECK (wagwe.is_admin());

-- -----------------------------------------------------------------------------
-- 5. Audit Log (Append-only; no UPDATE/DELETE for any role including admin)
-- -----------------------------------------------------------------------------
CREATE TABLE wagwe.audit_log (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  actor_id uuid REFERENCES auth.users(id),
  action text NOT NULL,
  target_table text NOT NULL,
  target_id text,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE wagwe.audit_log ENABLE ROW LEVEL SECURITY;

CREATE POLICY audit_log_admin_read ON wagwe.audit_log
  FOR SELECT TO authenticated
  USING (wagwe.is_admin());

REVOKE UPDATE, DELETE ON wagwe.audit_log FROM PUBLIC, anon, authenticated;

COMMIT;
