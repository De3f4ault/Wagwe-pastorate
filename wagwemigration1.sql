-- =============================================================================
-- THE WAGWE PASTORATE — production database, single migration
-- supabase/migrations/0001_wagwe_production.sql
--
-- PostgreSQL 15+ (Supabase default). Fresh Supabase project only.
-- Run with: supabase db push
--
-- I need these extensions enabled first (Dashboard -> Database -> Extensions):
--   * pg_cron    (I fail the migration without it — I don't want silent no-ops)
--   * pg_net     (I use it for the Storage clean-up worker)
--   * pgcrypto   (on by default)
--   * Vault      (Dashboard: Integrations > Vault; I store the service key there
--                 so it never sits in a database setting or a web page)
--
-- MY THREE ACTORS
--   Guest          -> Supabase role "anon".          Public read only.
--   Signed-in user -> Supabase role "authenticated". Own rows + member content.
--   Admin          -> "authenticated" + wagwe.profiles.role = 'admin'.
--   I made admin a data property, not a Postgres role. I check it live on every
--   query through auth.uid() and wagwe.is_admin(). That way revoking admin is
--   one UPDATE and takes effect on the next query — no waiting for a token to
--   expire, no re-login required.
--
-- MY MONEY, AUDIT, AND RATE-LIMITING RULES
--   * donations are immutable in their key fields and one-way in status.
--     I want a mistake correctable, never erasable.
--   * audit_log is append-only except the archive function's narrow path.
--   * rate_limit_hit(...) sits inside the WITH CHECK of my three non-money
--     insert policies, and it's also what the future M-Pesa Edge Function will
--     call at the top of initiate-payment.
--   * The M-Pesa Edge Function (not in this file) uses service_role and
--     bypasses RLS; my RLS policies here cover signed-in users and admins.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 0. EXTENSIONS, SCHEMA, SEARCH PATH
-- -----------------------------------------------------------------------------
-- Everything from BEGIN to COMMIT is one transaction: if any step fails,
-- nothing is applied. I'd rather start clean than start half-built.
BEGIN;

CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE EXTENSION IF NOT EXISTS pg_cron;
CREATE EXTENSION IF NOT EXISTS pg_net;

-- Vault ships with every Supabase project (Dashboard: Integrations > Vault).
-- I do NOT create it here — I just warn if it's missing, because my Storage
-- clean-up job reads from it. Better to warn than to silently fail later.
DO $vaultcheck$
BEGIN
  IF to_regclass('vault.decrypted_secrets') IS NULL THEN
    RAISE WARNING 'Vault is not enabled yet. Open Integrations > Vault in the dashboard and enable it before adding the secrets (post-deploy step 2).';
  END IF;
END
$vaultcheck$;

CREATE SCHEMA IF NOT EXISTS wagwe;
COMMENT ON SCHEMA wagwe IS 'The Wagwe Pastorate application schema.';

SET search_path = wagwe, public, auth, storage, extensions, pg_catalog;

-- -----------------------------------------------------------------------------
-- 1. DOMAINS
--    I accept Safaricom (2547…) and Airtel (2541…) because Daraja can settle
--    both. If the church ever moves to M-Pesa only, I tighten this to ^2547.
-- -----------------------------------------------------------------------------
CREATE DOMAIN ke_phone     AS text CHECK (VALUE ~ '^254[17][0-9]{8}$');
CREATE DOMAIN email_addr   AS text CHECK (VALUE = lower(VALUE) AND length(VALUE) <= 254 AND VALUE ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$');
CREATE DOMAIN url_https    AS text CHECK (length(VALUE) <= 2048 AND VALUE ~ '^https://[^[:space:]<>"'']+$');
CREATE DOMAIN url_youtube  AS text CHECK (length(VALUE) <= 2048 AND VALUE ~ '^https://(www\.|m\.)?(youtube\.com|youtu\.be|youtube-nocookie\.com)/[^[:space:]<>"'']+$');
CREATE DOMAIN church_code  AS text CHECK (VALUE IN ('ruwe', 'wagwe', 'sanda'));
CREATE DOMAIN name_text    AS text CHECK (VALUE = btrim(VALUE) AND length(VALUE) BETWEEN 1 AND 120);
CREATE DOMAIN title_text   AS text CHECK (VALUE = btrim(VALUE) AND length(VALUE) BETWEEN 1 AND 200);
CREATE DOMAIN store_path   AS text CHECK (VALUE ~ '^[A-Za-z0-9][A-Za-z0-9/_.-]{0,254}$' AND VALUE !~ '\.\.');

-- -----------------------------------------------------------------------------
-- 2. MIGRATION LEDGER
--    I want the database to remember which migrations ran, so I never
--    accidentally apply the same one twice.
-- -----------------------------------------------------------------------------
CREATE TABLE schema_migrations (
  version    text PRIMARY KEY,
  applied_at timestamptz NOT NULL DEFAULT now()
);

-- -----------------------------------------------------------------------------
-- 3. IDENTITY: one profile row per auth.users row
--    I don't want to own passwords — Supabase Auth does. I only store the
--    display name, phone, role, and active flag.
-- -----------------------------------------------------------------------------
CREATE TABLE profiles (
  id          uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name   name_text NOT NULL,
  phone_254   ke_phone,
  role        text NOT NULL DEFAULT 'user' CHECK (role IN ('user', 'member', 'admin')),
  is_active   boolean NOT NULL DEFAULT true,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);

CREATE FUNCTION handle_new_auth_user() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = wagwe, pg_temp AS
$$
BEGIN
  INSERT INTO wagwe.profiles (id, full_name, phone_254)
  VALUES (
    NEW.id,
    COALESCE(NULLIF(btrim(left(btrim(NEW.raw_user_meta_data ->> 'full_name'), 120)), ''), 'New member'),
    CASE WHEN btrim(NEW.raw_user_meta_data ->> 'phone_254') ~ '^254[17][0-9]{8}$' THEN btrim(NEW.raw_user_meta_data ->> 'phone_254') END
  );
  RETURN NEW;
END
$$;

CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION handle_new_auth_user();

-- -----------------------------------------------------------------------------
-- 4. IDENTITY HELPERS
--    I made these SECURITY DEFINER so a client can't read the profiles table
--    directly, but can still ask "am I an admin?" through a policy.
-- -----------------------------------------------------------------------------
CREATE FUNCTION app_user_id() RETURNS uuid LANGUAGE sql STABLE AS
$$ SELECT auth.uid() $$;

CREATE FUNCTION is_admin() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = wagwe, pg_temp AS
$$ SELECT EXISTS (SELECT 1 FROM profiles p WHERE p.id = auth.uid() AND p.role = 'admin' AND p.is_active) $$;

CREATE FUNCTION is_member() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = wagwe, pg_temp AS
$$ SELECT EXISTS (SELECT 1 FROM profiles p WHERE p.id = auth.uid() AND p.role IN ('member', 'admin') AND p.is_active) $$;

CREATE FUNCTION set_updated_at() RETURNS trigger LANGUAGE plpgsql AS
$$ BEGIN NEW.updated_at := now(); RETURN NEW; END $$;

CREATE FUNCTION stamp_review() RETURNS trigger LANGUAGE plpgsql SET search_path = wagwe, pg_catalog AS
$$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.status IS DISTINCT FROM OLD.status THEN
    IF NEW.status = 'pending' THEN
      NEW.reviewed_at := NULL; NEW.reviewed_by := NULL;
    ELSE
      NEW.reviewed_at := now(); NEW.reviewed_by := app_user_id();
    END IF;
  END IF;
  RETURN NEW;
END
$$;

-- When a member application is approved, I promote the user to 'member'.
-- When it's rejected, I demote back to 'user'. I do this at the DB level so
-- the admin UI can't forget to do it.
CREATE FUNCTION sync_member_role() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = wagwe, pg_temp AS
$$
BEGIN
  IF NEW.user_id IS NOT NULL THEN
    IF NEW.status = 'approved' THEN
      UPDATE profiles SET role = 'member' WHERE id = NEW.user_id AND role = 'user';
    ELSE
      UPDATE profiles SET role = 'user' WHERE id = NEW.user_id AND role = 'member';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE FUNCTION guard_users() RETURNS trigger LANGUAGE plpgsql SET search_path = wagwe, pg_catalog AS
$$
BEGIN
  IF (NEW.role IS DISTINCT FROM OLD.role OR NEW.is_active IS DISTINCT FROM OLD.is_active)
     AND current_user <> 'postgres' AND NOT is_admin() THEN
    RAISE EXCEPTION 'Only an administrator can change a role or an account status.' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END
$$;

-- I made this SECURITY DEFINER so only admins can call it, and inside it I
-- enforce the "at least one active admin" invariant. Non-technical admins
-- can't lock the church out.
CREATE FUNCTION admin_set_user_role(p_user uuid, p_role text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = wagwe, pg_temp AS
$$
BEGIN
  IF NOT is_admin() THEN RAISE EXCEPTION 'Administrators only.' USING ERRCODE = '42501'; END IF;
  IF p_role NOT IN ('user', 'member', 'admin') THEN RAISE EXCEPTION 'Unknown role: %', p_role; END IF;
  IF p_role <> 'admin' AND NOT EXISTS (SELECT 1 FROM profiles WHERE role = 'admin' AND is_active AND id <> p_user) THEN
    RAISE EXCEPTION 'There must always be at least one active administrator.';
  END IF;
  UPDATE profiles SET role = p_role WHERE id = p_user;
  IF NOT FOUND THEN RAISE EXCEPTION 'No such user.'; END IF;
END
$$;

CREATE FUNCTION admin_set_user_active(p_user uuid, p_active boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = wagwe, pg_temp AS
$$
BEGIN
  IF NOT is_admin() THEN RAISE EXCEPTION 'Administrators only.' USING ERRCODE = '42501'; END IF;
  IF NOT p_active AND NOT EXISTS (SELECT 1 FROM profiles WHERE role = 'admin' AND is_active AND id <> p_user) THEN
    RAISE EXCEPTION 'There must always be at least one active administrator.';
  END IF;
  UPDATE profiles SET is_active = p_active WHERE id = p_user;
  IF NOT FOUND THEN RAISE EXCEPTION 'No such user.'; END IF;
END
$$;

-- -----------------------------------------------------------------------------
-- 5. MONEY GUARDS
--    My strongest invariant. I'd rather a mistake be correctable than erasable.
--    A donation can go pending -> completed | failed | cancelled, but never
--    backwards. The amount, fund, phone, and receipt are frozen once written.
-- -----------------------------------------------------------------------------
CREATE FUNCTION donations_guard() RETURNS trigger LANGUAGE plpgsql AS
$$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'Donations are never deleted. Cancel the entry instead.' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'INSERT' THEN
    IF NEW.status = 'completed' AND NEW.completed_at IS NULL THEN NEW.completed_at := now(); END IF;
    RETURN NEW;
  END IF;
  IF NEW.amount_kes <> OLD.amount_kes OR NEW.target_type <> OLD.target_type OR NEW.method <> OLD.method
     OR NEW.fund_id IS DISTINCT FROM OLD.fund_id OR NEW.phone_254 IS DISTINCT FROM OLD.phone_254
     OR NEW.created_at <> OLD.created_at
     OR (NEW.user_id IS DISTINCT FROM OLD.user_id AND NEW.user_id IS NOT NULL)
     OR (OLD.mpesa_receipt IS NOT NULL AND NEW.mpesa_receipt IS DISTINCT FROM OLD.mpesa_receipt) THEN
    RAISE EXCEPTION 'The amount, fund, method, phone and receipt of a donation cannot be changed.' USING ERRCODE = '42501';
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF OLD.status = 'pending' AND NEW.status IN ('completed', 'failed', 'cancelled') THEN
      IF NEW.status = 'completed' AND NEW.completed_at IS NULL THEN NEW.completed_at := now(); END IF;
    ELSIF OLD.status = 'completed' AND NEW.status = 'cancelled' AND OLD.method <> 'stk' THEN
      NULL;   -- I allow a manual entry made by mistake to be cancelled.
    ELSIF OLD.status = 'failed' AND NEW.status = 'completed' AND OLD.method = 'stk' AND OLD.failure_reason = 'no_callback' THEN
      IF NEW.completed_at IS NULL THEN NEW.completed_at := now(); END IF;
      NEW.failure_reason := NULL;   -- Safaricom confirmed it after my 24h timeout
    ELSE
      RAISE EXCEPTION 'A donation cannot change from % to %.', OLD.status, NEW.status USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE FUNCTION stamp_settings() RETURNS trigger LANGUAGE plpgsql SET search_path = wagwe, pg_catalog AS
$$ BEGIN NEW.updated_by := app_user_id(); NEW.updated_at := now(); RETURN NEW; END $$;

-- -----------------------------------------------------------------------------
-- 6. AUDIT
--    I record changes to sensitive fields but never names, phones, or emails.
--    That way the log is useful without being a liability.
-- -----------------------------------------------------------------------------
CREATE FUNCTION audit_row() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = wagwe, pg_temp AS
$$
DECLARE
  keep text[] := string_to_array(coalesce(TG_ARGV[0], ''), ',');
  o jsonb := '{}'::jsonb; n jsonb := '{}'::jsonb;
  ko jsonb := '{}'::jsonb; kn jsonb := '{}'::jsonb;
  k text; rid text;
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') THEN o := to_jsonb(OLD); END IF;
  IF TG_OP IN ('INSERT', 'UPDATE') THEN n := to_jsonb(NEW); END IF;
  rid := (coalesce(NULLIF(n, '{}'::jsonb), o) ->> 'id');
  FOREACH k IN ARRAY keep LOOP
    IF TG_OP = 'UPDATE' AND (o -> k) IS NOT DISTINCT FROM (n -> k) THEN CONTINUE; END IF;
    IF o ? k THEN ko := ko || jsonb_build_object(k, o -> k); END IF;
    IF n ? k THEN kn := kn || jsonb_build_object(k, n -> k); END IF;
  END LOOP;
  IF TG_OP = 'UPDATE' AND ko = '{}'::jsonb AND kn = '{}'::jsonb THEN RETURN NULL; END IF;
  INSERT INTO audit_log (actor_user_id, db_role, action, table_name, row_key, old_data, new_data)
  VALUES (app_user_id(), current_setting('role', true), TG_OP, TG_TABLE_NAME, rid, NULLIF(ko, '{}'::jsonb), NULLIF(kn, '{}'::jsonb));
  RETURN NULL;
END
$$;

-- I want this to stay append-only except for one narrow exception: my own
-- archive function, running as postgres, moving rows older than 30 days.
CREATE FUNCTION block_modify() RETURNS trigger LANGUAGE plpgsql AS
$$
DECLARE ok boolean := false;
BEGIN
  IF TG_OP = 'DELETE'
     AND current_setting('wagwe.archiving', true) = 'on'
     AND current_user = 'postgres'
     AND OLD.at < now() - interval '30 days' THEN
    ok := true;
  END IF;
  IF NOT ok THEN
    RAISE EXCEPTION 'The audit log is append-only.' USING ERRCODE = '42501';
  END IF;
  RETURN OLD;
END
$$;

-- -----------------------------------------------------------------------------
-- 7. RATE LIMITING
--    A sliding window: window_start is set at the first hit, and expires when
--    window_secs elapses. Stricter than a clock-boundary window, which matters
--    for phone harassment prevention.
-- -----------------------------------------------------------------------------
CREATE TABLE rate_limits (
  key          text        NOT NULL,
  window_start timestamptz NOT NULL,
  window_secs  integer     NOT NULL CHECK (window_secs BETWEEN 1 AND 86400),
  count        integer     NOT NULL DEFAULT 0 CHECK (count >= 0),
  expires_at   timestamptz NOT NULL,
  PRIMARY KEY (key, window_start),
  CONSTRAINT rate_limits_expiry_consistent CHECK (expires_at = window_start + make_interval(secs => window_secs))
);
CREATE INDEX idx_rate_limits_expires ON rate_limits (expires_at);

CREATE FUNCTION rate_limit_hit(p_key text, p_limit integer, p_window_secs integer)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = wagwe, pg_temp AS
$$
DECLARE
  v_now timestamptz := clock_timestamp();
  v_ws  timestamptz;
  v_n   integer;
BEGIN
  IF p_key IS NULL OR btrim(p_key) = '' THEN RAISE EXCEPTION 'key required'; END IF;
  IF p_limit IS NULL OR p_limit < 1 THEN RAISE EXCEPTION 'limit must be >= 1'; END IF;
  IF p_window_secs IS NULL OR p_window_secs < 1 OR p_window_secs > 86400 THEN
    RAISE EXCEPTION 'window_secs must be between 1 and 86400';
  END IF;

  UPDATE rate_limits SET count = count + 1
   WHERE key = p_key AND expires_at > v_now
  RETURNING count INTO v_n;
  IF FOUND THEN RETURN v_n <= p_limit; END IF;

  v_ws := date_trunc('second', v_now);
  INSERT INTO rate_limits (key, window_start, window_secs, count, expires_at)
  VALUES (p_key, v_ws, p_window_secs, 1, v_ws + make_interval(secs => p_window_secs))
  ON CONFLICT (key, window_start) DO UPDATE SET count = rate_limits.count + 1
  RETURNING count INTO v_n;
  RETURN v_n <= p_limit;
END
$$;
REVOKE ALL ON FUNCTION rate_limit_hit(text, integer, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION rate_limit_hit(text, integer, integer) TO service_role;

-- -----------------------------------------------------------------------------
-- 8. BUSINESS TABLES
-- -----------------------------------------------------------------------------
CREATE TABLE funds (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  name       text NOT NULL CHECK (name = btrim(name) AND length(name) BETWEEN 1 AND 80),
  is_active  boolean NOT NULL DEFAULT true,
  sort_order integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX funds_name_lower_key ON funds (lower(name));

CREATE TABLE donations (
  id                  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  target_type         text NOT NULL CHECK (target_type IN ('church', 'developers')),
  fund_id             bigint REFERENCES funds(id) ON DELETE RESTRICT,
  user_id             uuid REFERENCES profiles(id) ON DELETE SET NULL,
  amount_kes          integer NOT NULL CHECK (amount_kes BETWEEN 1 AND 500000),
  phone_254           ke_phone,
  donor_name          text CHECK (donor_name IS NULL OR (donor_name = btrim(donor_name) AND length(donor_name) BETWEEN 1 AND 120)),
  note                text CHECK (note IS NULL OR length(note) <= 300),
  method              text NOT NULL DEFAULT 'stk' CHECK (method IN ('stk', 'paybill_manual', 'cash')),
  status              text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'completed', 'failed', 'cancelled')),
  mpesa_receipt       text CHECK (mpesa_receipt IS NULL OR mpesa_receipt ~ '^[A-Z0-9]{8,15}$'),
  merchant_request_id text CHECK (merchant_request_id IS NULL OR length(merchant_request_id) <= 100),
  checkout_request_id text CHECK (checkout_request_id IS NULL OR length(checkout_request_id) <= 100),
  failure_reason      text CHECK (failure_reason IS NULL OR length(failure_reason) <= 300),
  recorded_by         uuid REFERENCES profiles(id) ON DELETE RESTRICT,
  completed_at        timestamptz,
  created_at          timestamptz NOT NULL DEFAULT now() CHECK (created_at <= now() + interval '5 minutes'),
  CONSTRAINT donations_receipt_key UNIQUE (mpesa_receipt),
  CONSTRAINT donations_target_fund CHECK ((target_type = 'church' AND fund_id IS NOT NULL) OR (target_type = 'developers' AND fund_id IS NULL)),
  CONSTRAINT donations_phone_for_stk CHECK (method <> 'stk' OR phone_254 IS NOT NULL),
  CONSTRAINT donations_manual_recorded CHECK (method = 'stk' OR recorded_by IS NOT NULL),
  CONSTRAINT donations_dev_only_stk CHECK (target_type = 'church' OR method = 'stk'),
  CONSTRAINT donations_stk_receipt CHECK (NOT (method = 'stk' AND status = 'completed') OR mpesa_receipt IS NOT NULL),
  CONSTRAINT donations_completed_at CHECK (status <> 'completed' OR completed_at IS NOT NULL)
);
CREATE UNIQUE INDEX donations_checkout_key ON donations (checkout_request_id) WHERE checkout_request_id IS NOT NULL;

CREATE TABLE member_applications (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id          uuid REFERENCES profiles(id) ON DELETE SET NULL,
  full_name        name_text NOT NULL,
  phone_254        ke_phone NOT NULL,
  email            email_addr NOT NULL,
  diocese          name_text,
  pastorate        name_text,
  church           name_text,
  is_baptised      boolean,
  status           text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'inactive')),
  rejection_reason text CHECK (rejection_reason IS NULL OR length(rejection_reason) <= 500),
  reviewed_by      uuid REFERENCES profiles(id) ON DELETE SET NULL,
  reviewed_at      timestamptz,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT member_applications_review CHECK ((status = 'pending') = (reviewed_at IS NULL)),
  CONSTRAINT member_applications_reason CHECK (rejection_reason IS NULL OR status = 'rejected')
);

CREATE TABLE children_registrations (
  id                 bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  guardian_user_id   uuid REFERENCES profiles(id) ON DELETE SET NULL,
  child_name         name_text NOT NULL,
  date_of_birth      date NOT NULL CHECK (date_of_birth <= CURRENT_DATE),
  guardian_name      name_text NOT NULL,
  guardian_phone_254 ke_phone NOT NULL,
  diocese            name_text,
  pastorate          name_text,
  church             name_text,
  is_baptised        boolean,
  status             text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'inactive')),
  rejection_reason   text CHECK (rejection_reason IS NULL OR length(rejection_reason) <= 500),
  reviewed_by        uuid REFERENCES profiles(id) ON DELETE SET NULL,
  reviewed_at        timestamptz,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT children_registrations_review CHECK ((status = 'pending') = (reviewed_at IS NULL)),
  CONSTRAINT children_registrations_reason CHECK (rejection_reason IS NULL OR status = 'rejected')
);

CREATE TABLE sermon_requests (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id        uuid NOT NULL REFERENCES profiles(id) ON DELETE CASCADE,
  requested_date date NOT NULL,
  message        text CHECK (message IS NULL OR length(message) <= 500),
  status         text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'declined')),
  reviewed_by    uuid REFERENCES profiles(id) ON DELETE SET NULL,
  reviewed_at    timestamptz,
  created_at     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT sermon_requests_review CHECK ((status = 'pending') = (reviewed_at IS NULL))
);

CREATE TABLE announcements (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  category   text NOT NULL DEFAULT 'general' CHECK (category IN ('general', 'children')),
  tag        text NOT NULL DEFAULT 'News' CHECK (tag IN ('News', 'Announcement', 'Activity', 'Community service')),
  title      title_text NOT NULL,
  body       text NOT NULL CHECK (length(body) BETWEEN 1 AND 5000),
  image_url  url_https,
  posted_on  date NOT NULL DEFAULT CURRENT_DATE,
  created_by uuid REFERENCES profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE events (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  title       title_text NOT NULL,
  event_date  date NOT NULL,
  event_time  text NOT NULL CHECK (event_time = btrim(event_time) AND length(event_time) BETWEEN 1 AND 40),
  place       name_text NOT NULL,
  description text CHECK (description IS NULL OR length(description) <= 2000),
  created_by  uuid REFERENCES profiles(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE sermons (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  title       title_text NOT NULL,
  preacher    name_text NOT NULL,
  verse       name_text,
  sermon_date date NOT NULL,
  youtube_url url_youtube,
  created_by  uuid REFERENCES profiles(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);

-- I keep songs simple: a title, a category, and lyrics. I'll add YouTube
-- support in a later migration (see 0002) so this one stays deployable today.
CREATE TABLE songs (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  title      title_text NOT NULL,
  song_type  text NOT NULL CHECK (song_type IN ('Hymnal', 'Worship', 'Other')),
  lyrics     text NOT NULL CHECK (length(lyrics) BETWEEN 1 AND 20000),
  created_by uuid REFERENCES profiles(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE history_entries (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  church_slug church_code NOT NULL,
  title       title_text NOT NULL,
  body        text NOT NULL CHECK (length(body) BETWEEN 1 AND 20000),
  image_url   url_https,
  sort_order  integer NOT NULL DEFAULT 0,
  created_by  uuid REFERENCES profiles(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE history_photos (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  history_entry_id bigint NOT NULL REFERENCES history_entries(id) ON DELETE CASCADE,
  url              url_https NOT NULL,
  storage_path     store_path,
  caption          text CHECK (caption IS NULL OR length(caption) <= 300),
  sort_order       integer NOT NULL DEFAULT 0,
  created_by       uuid REFERENCES profiles(id) ON DELETE SET NULL,
  created_at       timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE gallery_albums (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  title        title_text NOT NULL,
  description  text CHECK (description IS NULL OR length(description) <= 1000),
  album_date   date,
  sort_order   integer NOT NULL DEFAULT 0,
  is_published boolean NOT NULL DEFAULT true,
  created_by   uuid REFERENCES profiles(id) ON DELETE SET NULL,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now()
);

-- I extended the source check to include 'external' so admins can paste links
-- from Cloudinary and similar hosts without uploading the file to us.
-- That keeps the church's storage bill low.
CREATE TABLE gallery_media (
  id                bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  album_id          bigint REFERENCES gallery_albums(id) ON DELETE SET NULL,
  media_type        text NOT NULL CHECK (media_type IN ('photo', 'video')),
  source            text NOT NULL DEFAULT 'upload' CHECK (source IN ('upload', 'youtube', 'external')),
  bucket            text NOT NULL DEFAULT 'gallery' CHECK (bucket IN ('gallery', 'gallery-private')),
  url               url_https NOT NULL,
  thumbnail_url     url_https,
  storage_path      store_path,
  mime_type         text CHECK (mime_type IN ('image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/webm')),
  file_size_bytes   bigint CHECK (file_size_bytes > 0),
  duration_seconds  smallint CHECK (duration_seconds BETWEEN 1 AND 180),
  width             integer CHECK (width BETWEEN 1 AND 20000),
  height            integer CHECK (height BETWEEN 1 AND 20000),
  caption           text CHECK (caption IS NULL OR length(caption) <= 300),
  alt_text          text CHECK (alt_text IS NULL OR length(alt_text) <= 300),
  church_slug       church_code,
  taken_on          date,
  visibility        text NOT NULL DEFAULT 'public' CHECK (visibility IN ('public', 'members')),
  contains_children boolean NOT NULL DEFAULT false,
  consent_confirmed boolean NOT NULL DEFAULT false,
  sort_order        integer NOT NULL DEFAULT 0,
  is_published      boolean NOT NULL DEFAULT true,
  created_by        uuid REFERENCES profiles(id) ON DELETE SET NULL,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT gallery_media_child_consent CHECK (NOT contains_children OR consent_confirmed),
  CONSTRAINT gallery_media_duration_video CHECK (media_type = 'video' OR duration_seconds IS NULL),
  CONSTRAINT gallery_media_bucket_visibility CHECK (source IN ('youtube', 'external') OR (visibility = 'public' AND bucket = 'gallery') OR (visibility = 'members' AND bucket = 'gallery-private')),
  CONSTRAINT gallery_media_shape CHECK (
    (source = 'upload' AND storage_path IS NOT NULL AND mime_type IS NOT NULL AND file_size_bytes IS NOT NULL AND (
        (media_type = 'photo' AND mime_type IN ('image/jpeg', 'image/png', 'image/webp') AND file_size_bytes <= 10485760)
     OR (media_type = 'video' AND mime_type IN ('video/mp4', 'video/webm') AND file_size_bytes <= 52428800 AND duration_seconds IS NOT NULL)))
    OR
    (source = 'youtube' AND media_type = 'video' AND storage_path IS NULL
        AND url ~ '^https://(www\.|m\.)?(youtube\.com|youtu\.be|youtube-nocookie\.com)/')
    OR
    (source = 'external' AND media_type = 'photo' AND storage_path IS NULL AND visibility = 'public'
        AND url ~ '^https://(res\.cloudinary\.com|i\.ibb\.co|images\.unsplash\.com|cdn\.pixabay\.com)/')
  )
);

CREATE TABLE site_settings (
  id              smallint PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  brand           text NOT NULL DEFAULT 'WAGWE' CHECK (length(brand) BETWEEN 1 AND 40),
  brand_sub       text NOT NULL DEFAULT 'PASTORATE' CHECK (length(brand_sub) BETWEEN 1 AND 40),
  service_time    text NOT NULL DEFAULT 'Saturday, 9:00 am' CHECK (length(service_time) BETWEEN 1 AND 80),
  whatsapp_number text CHECK (whatsapp_number IS NULL OR whatsapp_number ~ '^254[0-9]{9}$'),
  group_link      text CHECK (group_link IS NULL OR group_link ~ '^https://chat\.whatsapp\.com/[A-Za-z0-9]+$'),
  live_video_url  url_youtube,
  paybill_number  text CHECK (paybill_number IS NULL OR paybill_number ~ '^[0-9]{5,7}$'),
  account_number  text CHECK (account_number IS NULL OR account_number ~ '^[A-Za-z0-9._-]{1,20}$'),
  updated_by      uuid REFERENCES profiles(id) ON DELETE SET NULL,
  updated_at      timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE audit_log (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  at            timestamptz NOT NULL DEFAULT now(),
  actor_user_id uuid,
  db_role       text,
  action        text NOT NULL,
  table_name    text NOT NULL,
  row_key       text,
  old_data      jsonb,
  new_data      jsonb
);

CREATE TABLE audit_log_archive (LIKE audit_log INCLUDING DEFAULTS INCLUDING CONSTRAINTS INCLUDING IDENTITY);

-- My queue for files that need to be removed from Storage. I don't delete
-- synchronously — I enqueue and let a cron job retry until Storage confirms.
CREATE TABLE storage_gc (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  bucket_id    text NOT NULL,
  object_path  text NOT NULL,
  enqueued_at  timestamptz NOT NULL DEFAULT now(),
  attempts     smallint NOT NULL DEFAULT 0 CHECK (attempts >= 0),
  last_error   text CHECK (last_error IS NULL OR length(last_error) <= 500),
  request_id   bigint,
  requested_at timestamptz,
  CONSTRAINT storage_gc_unique UNIQUE (bucket_id, object_path)
);

-- -----------------------------------------------------------------------------
-- 7b. RATE LIMITING FOR SIGNED-IN USERS
--     I build the key from auth.uid() inside the function, so a client can't
--     spend or exhaust another person's limit.
-- -----------------------------------------------------------------------------
CREATE FUNCTION rate_limit_self(p_action text, p_limit integer, p_window_secs integer)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = wagwe, pg_temp AS
$$
BEGIN
  IF auth.uid() IS NULL THEN RETURN false; END IF;
  IF p_action NOT IN ('member_app', 'children_reg', 'sermon_req') THEN
    RAISE EXCEPTION 'Unknown rate-limit action.';
  END IF;
  RETURN rate_limit_hit(p_action || ':' || auth.uid()::text, p_limit, p_window_secs);
END
$$;
REVOKE ALL ON FUNCTION rate_limit_self(text, integer, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION rate_limit_self(text, integer, integer) TO authenticated, service_role;

-- -----------------------------------------------------------------------------
-- 5b. SMALL GUARDS
-- -----------------------------------------------------------------------------
-- I want the database, not the browser, to stamp who created a row.
CREATE FUNCTION stamp_created_by() RETURNS trigger LANGUAGE plpgsql SET search_path = wagwe, pg_catalog AS
$$ BEGIN NEW.created_by := auth.uid(); RETURN NEW; END $$;

CREATE FUNCTION validate_sermon_request() RETURNS trigger LANGUAGE plpgsql SET search_path = wagwe, pg_catalog AS
$$
BEGIN
  IF NEW.requested_date < CURRENT_DATE OR NEW.requested_date > CURRENT_DATE + 366 THEN
    RAISE EXCEPTION 'Choose a date from today up to one year ahead.' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END
$$;

CREATE FUNCTION validate_child_registration() RETURNS trigger LANGUAGE plpgsql SET search_path = wagwe, pg_catalog AS
$$
BEGIN
  IF NEW.date_of_birth < CURRENT_DATE - interval '18 years' THEN
    RAISE EXCEPTION 'Only children under 18 can be registered here.' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END
$$;

-- -----------------------------------------------------------------------------
-- 13b. PAYMENTS API FOR THE M-PESA EDGE FUNCTION (service_role only)
--      I don't let the Edge Function write to donations directly. It calls
--      these three functions instead, so the invariants hold even if the
--      function has a bug.
-- -----------------------------------------------------------------------------
CREATE FUNCTION create_pending_donation(
  p_target text, p_fund bigint, p_amount integer, p_phone text,
  p_name text, p_note text, p_user uuid, p_ip text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = wagwe, pg_temp AS
$$
DECLARE v_id bigint;
BEGIN
  IF p_phone IS NULL OR p_phone !~ '^254[17][0-9]{8}$' THEN RAISE EXCEPTION 'invalid_phone'; END IF;
  IF p_target = 'church' AND NOT EXISTS (SELECT 1 FROM funds WHERE id = p_fund AND is_active) THEN
    RAISE EXCEPTION 'invalid_fund';
  END IF;
  -- I cap by number, by IP, and by account — the phone cap is the most
  -- important one, because every prompt goes to a real phone.
  IF NOT rate_limit_hit('phone:' || p_phone, 3, 3600) THEN RAISE EXCEPTION 'rate_limited'; END IF;
  IF p_ip IS NOT NULL AND NOT rate_limit_hit('ip:' || p_ip, 20, 3600) THEN RAISE EXCEPTION 'rate_limited'; END IF;
  IF p_user IS NOT NULL AND NOT rate_limit_hit('donor:' || p_user::text, 20, 3600) THEN RAISE EXCEPTION 'rate_limited'; END IF;
  -- Don't stack prompts on the same phone while one is still waiting.
  IF EXISTS (SELECT 1 FROM donations WHERE phone_254 = p_phone AND status = 'pending' AND method = 'stk'
              AND created_at > now() - interval '3 minutes') THEN
    RAISE EXCEPTION 'prompt_pending';
  END IF;
  INSERT INTO donations (target_type, fund_id, user_id, amount_kes, phone_254, donor_name, note)
  VALUES (p_target, CASE WHEN p_target = 'church' THEN p_fund END, p_user, p_amount, p_phone,
          NULLIF(btrim(p_name), ''), NULLIF(btrim(p_note), ''))
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

CREATE FUNCTION set_donation_checkout(p_id bigint, p_merchant text, p_checkout text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = wagwe, pg_temp AS
$$
BEGIN
  UPDATE donations SET merchant_request_id = p_merchant, checkout_request_id = p_checkout
   WHERE id = p_id AND status = 'pending' AND checkout_request_id IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'donation_not_pending'; END IF;
END
$$;

-- I made this idempotent: Safaricom may retry the callback. If the row is
-- already completed, I return 'already_completed' and do nothing.
CREATE FUNCTION settle_donation(p_checkout text, p_result_code integer, p_receipt text, p_amount integer, p_failure text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = wagwe, pg_temp AS
$$
DECLARE d donations%ROWTYPE;
BEGIN
  SELECT * INTO d FROM donations WHERE checkout_request_id = p_checkout FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'unknown_checkout'; END IF;
  IF d.status = 'completed' THEN RETURN 'already_completed'; END IF;
  IF p_result_code = 0 THEN
    IF p_receipt IS NULL OR p_receipt !~ '^[A-Z0-9]{8,15}$' THEN RAISE EXCEPTION 'invalid_receipt'; END IF;
    IF p_amount IS DISTINCT FROM d.amount_kes THEN RAISE EXCEPTION 'amount_mismatch'; END IF;
    UPDATE donations SET status = 'completed', mpesa_receipt = p_receipt, completed_at = now() WHERE id = d.id;
    RETURN 'completed';
  END IF;
  IF d.status = 'pending' THEN
    UPDATE donations SET status = 'failed', failure_reason = left(coalesce(p_failure, 'result_' || p_result_code), 300) WHERE id = d.id;
  END IF;
  RETURN 'failed';
END
$$;

REVOKE ALL ON FUNCTION create_pending_donation(text, bigint, integer, text, text, text, uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION set_donation_checkout(bigint, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION settle_donation(text, integer, text, integer, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION create_pending_donation(text, bigint, integer, text, text, text, uuid, text) TO service_role;
GRANT EXECUTE ON FUNCTION set_donation_checkout(bigint, text, text) TO service_role;
GRANT EXECUTE ON FUNCTION settle_donation(text, integer, text, integer, text) TO service_role;

-- -----------------------------------------------------------------------------
-- 9. INDEXES
--    I index foreign keys and the "list newest first" queries the site uses.
-- -----------------------------------------------------------------------------
CREATE INDEX idx_donations_user         ON donations (user_id);
CREATE INDEX idx_donations_fund         ON donations (fund_id);
CREATE INDEX idx_donations_recorded_by  ON donations (recorded_by);
CREATE INDEX idx_donations_list         ON donations (target_type, created_at DESC);
CREATE INDEX idx_member_apps_status     ON member_applications (status);
CREATE UNIQUE INDEX member_applications_one_open ON member_applications (user_id) WHERE status IN ('pending', 'approved');
CREATE INDEX idx_member_apps_reviewer   ON member_applications (reviewed_by);
CREATE INDEX idx_children_status        ON children_registrations (status);
CREATE INDEX idx_children_guardian      ON children_registrations (guardian_user_id);
CREATE INDEX idx_children_reviewer      ON children_registrations (reviewed_by);
CREATE INDEX idx_sermon_requests_user   ON sermon_requests (user_id);
CREATE INDEX idx_sermon_requests_status ON sermon_requests (status);
CREATE INDEX idx_announcements_list     ON announcements (category, posted_on DESC);
CREATE INDEX idx_events_date            ON events (event_date);
CREATE INDEX idx_sermons_date           ON sermons (sermon_date DESC);
CREATE INDEX idx_history_church         ON history_entries (church_slug, sort_order);
CREATE INDEX idx_history_photos_entry   ON history_photos (history_entry_id, sort_order);
CREATE INDEX idx_gallery_albums_list    ON gallery_albums (is_published, sort_order, created_at DESC);
CREATE INDEX idx_gallery_media_album    ON gallery_media (album_id, sort_order);
CREATE INDEX idx_gallery_media_list     ON gallery_media (is_published, visibility, created_at DESC);
CREATE INDEX idx_gallery_media_church   ON gallery_media (church_slug) WHERE church_slug IS NOT NULL;
CREATE INDEX idx_audit_row              ON audit_log (table_name, row_key);
CREATE INDEX idx_audit_time             ON audit_log (at DESC);
CREATE INDEX idx_audit_archive_time     ON audit_log_archive (at DESC);
CREATE INDEX idx_audit_archive_row      ON audit_log_archive (table_name, row_key);
CREATE INDEX idx_storage_gc_pending     ON storage_gc (enqueued_at) WHERE attempts < 10;

-- -----------------------------------------------------------------------------
-- 10. TRIGGERS
-- -----------------------------------------------------------------------------
CREATE TRIGGER trg_profiles_updated  BEFORE UPDATE ON profiles FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_profiles_guard    BEFORE UPDATE ON profiles FOR EACH ROW EXECUTE FUNCTION guard_users();

CREATE TRIGGER trg_member_apps_updated BEFORE UPDATE ON member_applications FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_children_updated    BEFORE UPDATE ON children_registrations FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_announcements_updated BEFORE UPDATE ON announcements FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_events_updated      BEFORE UPDATE ON events FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_sermons_updated     BEFORE UPDATE ON sermons FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_songs_updated       BEFORE UPDATE ON songs FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_history_updated     BEFORE UPDATE ON history_entries FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_gallery_albums_updated BEFORE UPDATE ON gallery_albums FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_gallery_media_updated  BEFORE UPDATE ON gallery_media FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE TRIGGER trg_settings_stamp      BEFORE UPDATE ON site_settings FOR EACH ROW EXECUTE FUNCTION stamp_settings();

CREATE TRIGGER trg_member_apps_review  BEFORE UPDATE ON member_applications FOR EACH ROW EXECUTE FUNCTION stamp_review();
CREATE TRIGGER trg_children_review     BEFORE UPDATE ON children_registrations FOR EACH ROW EXECUTE FUNCTION stamp_review();
CREATE TRIGGER trg_sermon_requests_review BEFORE UPDATE ON sermon_requests FOR EACH ROW EXECUTE FUNCTION stamp_review();
CREATE TRIGGER trg_member_role_sync    AFTER INSERT OR UPDATE OF status ON member_applications FOR EACH ROW EXECUTE FUNCTION sync_member_role();

CREATE TRIGGER trg_donations_guard BEFORE INSERT OR UPDATE OR DELETE ON donations FOR EACH ROW EXECUTE FUNCTION donations_guard();

CREATE TRIGGER trg_audit_profiles AFTER UPDATE ON profiles FOR EACH ROW
  WHEN (OLD.role IS DISTINCT FROM NEW.role OR OLD.is_active IS DISTINCT FROM NEW.is_active) EXECUTE FUNCTION audit_row('role,is_active');
CREATE TRIGGER trg_audit_member_apps AFTER UPDATE ON member_applications FOR EACH ROW
  WHEN (OLD.status IS DISTINCT FROM NEW.status OR OLD.rejection_reason IS DISTINCT FROM NEW.rejection_reason)
  EXECUTE FUNCTION audit_row('status,rejection_reason');
CREATE TRIGGER trg_audit_children AFTER UPDATE ON children_registrations FOR EACH ROW
  WHEN (OLD.status IS DISTINCT FROM NEW.status OR OLD.rejection_reason IS DISTINCT FROM NEW.rejection_reason)
  EXECUTE FUNCTION audit_row('status,rejection_reason');
CREATE TRIGGER trg_audit_sermon_requests AFTER UPDATE ON sermon_requests FOR EACH ROW
  WHEN (OLD.status IS DISTINCT FROM NEW.status) EXECUTE FUNCTION audit_row('status');
CREATE TRIGGER trg_audit_donations AFTER INSERT OR UPDATE ON donations FOR EACH ROW EXECUTE FUNCTION audit_row('status,amount_kes,method,target_type,mpesa_receipt');
CREATE TRIGGER trg_audit_funds AFTER INSERT OR UPDATE OR DELETE ON funds FOR EACH ROW EXECUTE FUNCTION audit_row('name,is_active');
CREATE TRIGGER trg_audit_settings AFTER UPDATE ON site_settings FOR EACH ROW
  EXECUTE FUNCTION audit_row('service_time,whatsapp_number,group_link,live_video_url,paybill_number,account_number');
CREATE TRIGGER trg_audit_gallery AFTER INSERT OR UPDATE OR DELETE ON gallery_media FOR EACH ROW
  EXECUTE FUNCTION audit_row('media_type,visibility,is_published,contains_children,consent_confirmed');

CREATE TRIGGER trg_audit_no_update BEFORE UPDATE OR DELETE ON audit_log FOR EACH ROW EXECUTE FUNCTION block_modify();
CREATE TRIGGER trg_audit_no_truncate BEFORE TRUNCATE ON audit_log FOR EACH STATEMENT EXECUTE FUNCTION block_modify();
CREATE TRIGGER trg_audit_archive_no_update BEFORE UPDATE OR DELETE ON audit_log_archive FOR EACH ROW EXECUTE FUNCTION block_modify();
CREATE TRIGGER trg_audit_archive_no_truncate BEFORE TRUNCATE ON audit_log_archive FOR EACH STATEMENT EXECUTE FUNCTION block_modify();

-- I want created_by stamped by the database, never by the browser.
CREATE TRIGGER trg_announcements_creator BEFORE INSERT ON announcements FOR EACH ROW EXECUTE FUNCTION stamp_created_by();
CREATE TRIGGER trg_events_creator        BEFORE INSERT ON events FOR EACH ROW EXECUTE FUNCTION stamp_created_by();
CREATE TRIGGER trg_sermons_creator       BEFORE INSERT ON sermons FOR EACH ROW EXECUTE FUNCTION stamp_created_by();
CREATE TRIGGER trg_songs_creator         BEFORE INSERT ON songs FOR EACH ROW EXECUTE FUNCTION stamp_created_by();
CREATE TRIGGER trg_history_creator       BEFORE INSERT ON history_entries FOR EACH ROW EXECUTE FUNCTION stamp_created_by();
CREATE TRIGGER trg_history_photos_creator BEFORE INSERT ON history_photos FOR EACH ROW EXECUTE FUNCTION stamp_created_by();
CREATE TRIGGER trg_gallery_albums_creator BEFORE INSERT ON gallery_albums FOR EACH ROW EXECUTE FUNCTION stamp_created_by();
CREATE TRIGGER trg_gallery_media_creator  BEFORE INSERT ON gallery_media FOR EACH ROW EXECUTE FUNCTION stamp_created_by();
CREATE TRIGGER trg_sermon_requests_valid  BEFORE INSERT ON sermon_requests FOR EACH ROW EXECUTE FUNCTION validate_sermon_request();
CREATE TRIGGER trg_children_valid         BEFORE INSERT ON children_registrations FOR EACH ROW EXECUTE FUNCTION validate_child_registration();

-- -----------------------------------------------------------------------------
-- 11. STORAGE: BUCKETS AND POLICIES
--     gallery          PUBLIC bucket, holds only public items. Anyone with the
--                      link can open a file, so I use unguessable file names.
--     gallery-private  PRIVATE bucket for members-only items. I serve those
--                      through short-lived signed links, so the members-only
--                      rule really holds.
-- -----------------------------------------------------------------------------
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES
  ('gallery', 'gallery', true, 52428800,
   ARRAY['image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/webm']),
  ('gallery-private', 'gallery-private', false, 52428800,
   ARRAY['image/jpeg', 'image/png', 'image/webp', 'video/mp4', 'video/webm'])
ON CONFLICT (id) DO UPDATE
  SET public = EXCLUDED.public,
      file_size_limit = EXCLUDED.file_size_limit,
      allowed_mime_types = EXCLUDED.allowed_mime_types;

CREATE POLICY wagwe_gallery_read_public ON storage.objects
  FOR SELECT TO authenticated
  USING (bucket_id = 'gallery' AND EXISTS (
    SELECT 1 FROM wagwe.gallery_media gm
     WHERE gm.bucket = 'gallery' AND gm.storage_path = storage.objects.name
       AND gm.is_published AND gm.visibility = 'public'));

CREATE POLICY wagwe_gallery_admin_read ON storage.objects
  FOR SELECT TO authenticated
  USING (bucket_id = 'gallery' AND (SELECT wagwe.is_admin()));

CREATE POLICY wagwe_gallery_admin_insert ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'gallery' AND (SELECT wagwe.is_admin())
    AND array_length(storage.foldername(name), 1) >= 1
    AND (storage.foldername(name))[1] ~ '^[0-9]+$');

CREATE POLICY wagwe_gallery_admin_update ON storage.objects
  FOR UPDATE TO authenticated
  USING (bucket_id = 'gallery' AND (SELECT wagwe.is_admin()))
  WITH CHECK (bucket_id = 'gallery' AND (SELECT wagwe.is_admin()));

CREATE POLICY wagwe_gallery_admin_delete ON storage.objects
  FOR DELETE TO authenticated
  USING (bucket_id = 'gallery' AND (SELECT wagwe.is_admin()));

CREATE POLICY wagwe_private_read_members ON storage.objects
  FOR SELECT TO authenticated
  USING (bucket_id = 'gallery-private' AND (SELECT wagwe.is_member()) AND EXISTS (
    SELECT 1 FROM wagwe.gallery_media gm
     WHERE gm.bucket = 'gallery-private' AND gm.storage_path = storage.objects.name AND gm.is_published));

CREATE POLICY wagwe_private_admin_read ON storage.objects
  FOR SELECT TO authenticated
  USING (bucket_id = 'gallery-private' AND (SELECT wagwe.is_admin()));

CREATE POLICY wagwe_private_admin_insert ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'gallery-private' AND (SELECT wagwe.is_admin())
    AND array_length(storage.foldername(name), 1) >= 1
    AND (storage.foldername(name))[1] ~ '^[0-9]+$');

CREATE POLICY wagwe_private_admin_update ON storage.objects
  FOR UPDATE TO authenticated
  USING (bucket_id = 'gallery-private' AND (SELECT wagwe.is_admin()))
  WITH CHECK (bucket_id = 'gallery-private' AND (SELECT wagwe.is_admin()));

CREATE POLICY wagwe_private_admin_delete ON storage.objects
  FOR DELETE TO authenticated
  USING (bucket_id = 'gallery-private' AND (SELECT wagwe.is_admin()));

-- -----------------------------------------------------------------------------
-- 12. STORAGE HELPERS
-- -----------------------------------------------------------------------------
CREATE FUNCTION storage_object_exists(p_bucket text, p_path text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = wagwe, storage, pg_temp AS
$$ SELECT EXISTS (SELECT 1 FROM storage.objects WHERE bucket_id = p_bucket AND name = p_path) $$;
REVOKE ALL ON FUNCTION storage_object_exists(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION storage_object_exists(text, text) TO service_role;

-- Before I let a row go live, I verify the file actually exists in Storage.
-- If it doesn't, I hide the row instead of publishing a broken image.
CREATE FUNCTION gallery_media_storage_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = wagwe, storage, pg_temp AS
$$
BEGIN
  IF TG_OP IN ('INSERT', 'UPDATE') THEN
    IF NEW.source = 'upload' THEN
      IF NEW.storage_path IS NULL THEN
        RAISE EXCEPTION 'gallery_media: storage_path is required when source = ''upload''';
      END IF;
      IF NEW.is_published AND NOT storage_object_exists(NEW.bucket, NEW.storage_path) THEN
        NEW.is_published := false;
      END IF;
    END IF;
  END IF;

  IF TG_OP = 'DELETE' AND OLD.source = 'upload' AND OLD.storage_path IS NOT NULL THEN
    INSERT INTO storage_gc (bucket_id, object_path) VALUES (OLD.bucket, OLD.storage_path)
    ON CONFLICT (bucket_id, object_path) DO NOTHING;
  END IF;

  IF TG_OP = 'UPDATE' AND OLD.source = 'upload' AND OLD.storage_path IS NOT NULL
     AND (OLD.storage_path IS DISTINCT FROM NEW.storage_path OR OLD.bucket IS DISTINCT FROM NEW.bucket) THEN
    INSERT INTO storage_gc (bucket_id, object_path) VALUES (OLD.bucket, OLD.storage_path)
    ON CONFLICT (bucket_id, object_path) DO NOTHING;
  END IF;

  RETURN COALESCE(NEW, OLD);
END
$$;

CREATE TRIGGER trg_gallery_media_storage_guard
  BEFORE INSERT OR UPDATE OR DELETE ON gallery_media
  FOR EACH ROW EXECUTE FUNCTION gallery_media_storage_guard();

-- I delete orphaned files through the Storage API. The service key lives in
-- Vault (never in a database setting), each request is followed up, and a
-- row is removed only when Storage confirms the file is gone.
CREATE FUNCTION storage_gc_process(p_limit integer DEFAULT 20)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = wagwe, extensions, pg_temp AS
$$
DECLARE
  v_url text; v_key text; v_row record; v_n integer := 0; v_hdr jsonb; v_status integer; v_id bigint;
BEGIN
  SELECT decrypted_secret INTO v_url FROM vault.decrypted_secrets WHERE name = 'wagwe_supabase_url';
  SELECT decrypted_secret INTO v_key FROM vault.decrypted_secrets WHERE name = 'wagwe_service_role_key';
  IF v_url IS NULL OR v_key IS NULL THEN
    RAISE EXCEPTION 'storage_gc_process: Vault secrets wagwe_supabase_url and wagwe_service_role_key are not set.';
  END IF;
  v_hdr := jsonb_build_object('Authorization', 'Bearer ' || v_key, 'apikey', v_key);

  -- 1. Follow up requests sent earlier
  FOR v_row IN SELECT id, request_id, requested_at FROM storage_gc WHERE request_id IS NOT NULL FOR UPDATE SKIP LOCKED LOOP
    SELECT status_code INTO v_status FROM net._http_response WHERE id = v_row.request_id;
    IF FOUND AND v_status IN (200, 204, 404) THEN
      DELETE FROM storage_gc WHERE id = v_row.id;
    ELSIF FOUND THEN
      UPDATE storage_gc SET attempts = attempts + 1, last_error = 'HTTP ' || coalesce(v_status::text, '?'), request_id = NULL WHERE id = v_row.id;
    ELSIF v_row.requested_at < now() - interval '1 hour' THEN
      UPDATE storage_gc SET attempts = attempts + 1, last_error = 'no response', request_id = NULL WHERE id = v_row.id;
    END IF;
  END LOOP;

  -- 2. Send new delete requests
  FOR v_row IN SELECT * FROM storage_gc WHERE request_id IS NULL AND attempts < 10 ORDER BY enqueued_at LIMIT p_limit FOR UPDATE SKIP LOCKED LOOP
    v_id := net.http_delete(url := v_url || '/storage/v1/object/' || v_row.bucket_id || '/' || v_row.object_path, headers := v_hdr);
    UPDATE storage_gc SET request_id = v_id, requested_at = now() WHERE id = v_row.id;
    v_n := v_n + 1;
  END LOOP;
  RETURN v_n;
END
$$;
REVOKE ALL ON FUNCTION storage_gc_process(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION storage_gc_process(integer) TO service_role;

-- -----------------------------------------------------------------------------
-- 13. SCHEDULED JOBS
-- -----------------------------------------------------------------------------
CREATE FUNCTION donations_reconcile_stale(p_older_than interval DEFAULT interval '24 hours')
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = wagwe, pg_temp AS
$$
DECLARE v_n integer;
BEGIN
  IF p_older_than < interval '1 hour' THEN RAISE EXCEPTION 'Refusing to reconcile donations newer than 1 hour.'; END IF;
  UPDATE donations SET status = 'failed', failure_reason = COALESCE(failure_reason, 'no_callback')
   WHERE status = 'pending' AND method = 'stk' AND created_at < now() - p_older_than;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN v_n;
END
$$;
REVOKE ALL ON FUNCTION donations_reconcile_stale(interval) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION donations_reconcile_stale(interval) TO service_role;

CREATE FUNCTION audit_log_archive_run(p_older_than interval DEFAULT interval '2 years')
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = wagwe, pg_temp AS
$$
DECLARE v_n integer;
BEGIN
  IF p_older_than < interval '30 days' THEN RAISE EXCEPTION 'Refusing to archive audit rows newer than 30 days.'; END IF;
  PERFORM set_config('wagwe.archiving', 'on', true);
  WITH moved AS (DELETE FROM audit_log WHERE at < now() - p_older_than RETURNING *)
  INSERT INTO audit_log_archive OVERRIDING SYSTEM VALUE SELECT * FROM moved;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  PERFORM set_config('wagwe.archiving', 'off', true);
  RETURN v_n;
END
$$;
REVOKE ALL ON FUNCTION audit_log_archive_run(interval) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION audit_log_archive_run(interval) TO service_role;

SELECT cron.unschedule('wagwe_reconcile_donations') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'wagwe_reconcile_donations');
SELECT cron.schedule('wagwe_reconcile_donations', '*/15 * * * *', $$SELECT wagwe.donations_reconcile_stale(interval '24 hours')$$);

SELECT cron.unschedule('wagwe_archive_audit_log') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'wagwe_archive_audit_log');
SELECT cron.schedule('wagwe_archive_audit_log', '17 3 * * *', $$SELECT wagwe.audit_log_archive_run(interval '2 years')$$);

SELECT cron.unschedule('wagwe_purge_rate_limits') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'wagwe_purge_rate_limits');
SELECT cron.schedule('wagwe_purge_rate_limits', '*/10 * * * *', $$DELETE FROM wagwe.rate_limits WHERE expires_at < now() - interval '1 hour'$$);

SELECT cron.unschedule('wagwe_storage_gc') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'wagwe_storage_gc');
SELECT cron.schedule('wagwe_storage_gc', '*/10 * * * *', $$SELECT wagwe.storage_gc_process(20)$$);

SELECT cron.unschedule('wagwe_storage_gc_purge') WHERE EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'wagwe_storage_gc_purge');
SELECT cron.schedule('wagwe_storage_gc_purge', '23 * * * *', $$DELETE FROM wagwe.storage_gc WHERE attempts >= 10 AND enqueued_at < now() - interval '14 days'$$);

-- -----------------------------------------------------------------------------
-- 14. ENABLE RLS ON EVERY TABLE
-- -----------------------------------------------------------------------------
DO $$
DECLARE t text;
BEGIN
  FOR t IN SELECT c.relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
            WHERE n.nspname = 'wagwe' AND c.relkind = 'r' AND c.relname <> 'schema_migrations' LOOP
    EXECUTE format('ALTER TABLE wagwe.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
END
$$;

-- -----------------------------------------------------------------------------
-- 15. POLICIES — PUBLIC CONTENT
-- -----------------------------------------------------------------------------
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['announcements', 'events', 'sermons', 'songs', 'history_entries', 'history_photos'] LOOP
    EXECUTE format('CREATE POLICY %I ON wagwe.%I FOR SELECT TO anon, authenticated USING (true)', t || '_read', t);
    EXECUTE format('CREATE POLICY %I ON wagwe.%I FOR ALL TO authenticated USING ((SELECT wagwe.is_admin())) WITH CHECK ((SELECT wagwe.is_admin()))', t || '_admin', t);
  END LOOP;
END
$$;

CREATE POLICY funds_read  ON funds FOR SELECT TO anon, authenticated USING (is_active);
CREATE POLICY funds_admin ON funds FOR ALL TO authenticated USING ((SELECT is_admin())) WITH CHECK ((SELECT is_admin()));

CREATE POLICY settings_read   ON site_settings FOR SELECT TO anon, authenticated USING (true);
CREATE POLICY settings_update ON site_settings FOR UPDATE TO authenticated USING ((SELECT is_admin())) WITH CHECK ((SELECT is_admin()));

CREATE POLICY albums_read  ON gallery_albums FOR SELECT TO anon, authenticated USING (is_published);
CREATE POLICY albums_admin ON gallery_albums FOR ALL TO authenticated USING ((SELECT is_admin())) WITH CHECK ((SELECT is_admin()));

CREATE POLICY media_anon   ON gallery_media FOR SELECT TO anon USING (is_published AND visibility = 'public');
CREATE POLICY media_user   ON gallery_media FOR SELECT TO authenticated USING (is_published AND (visibility = 'public' OR (SELECT is_member())));
CREATE POLICY media_admin  ON gallery_media FOR ALL TO authenticated USING ((SELECT is_admin())) WITH CHECK ((SELECT is_admin()));

-- -----------------------------------------------------------------------------
-- 16. POLICIES — IDENTITY
-- -----------------------------------------------------------------------------
CREATE POLICY profiles_self_read   ON profiles FOR SELECT TO authenticated USING (id = (SELECT app_user_id()));
CREATE POLICY profiles_self_update ON profiles FOR UPDATE TO authenticated USING (id = (SELECT app_user_id())) WITH CHECK (id = (SELECT app_user_id()));
CREATE POLICY profiles_admin_read  ON profiles FOR SELECT TO authenticated USING ((SELECT is_admin()));
-- I let admins read profiles but not write them directly. Roles change only
-- through admin_set_user_role() / admin_set_user_active(), which protect the
-- last admin from being demoted.

-- -----------------------------------------------------------------------------
-- 17. POLICIES — INSERTS WITH RATE LIMITING
--     I cap the three non-money insert paths per user:
--       member_applications : 1 per 24h   (a second active app is also
--                                          prevented by the partial unique index)
--       children_registrations : 5 per 24h
--       sermon_requests : 3 per 24h
--     To change a limit, edit the number in the matching WITH CHECK and redeploy.
--     Admins are still able to insert without a limit via their admin policy.
-- -----------------------------------------------------------------------------
CREATE POLICY apps_self_read   ON member_applications FOR SELECT TO authenticated USING (user_id = (SELECT app_user_id()));
CREATE POLICY apps_self_insert ON member_applications FOR INSERT TO authenticated
  WITH CHECK (
    user_id = (SELECT app_user_id())
    AND status = 'pending'
    AND email = lower(coalesce(auth.jwt() ->> 'email', ''))
    AND wagwe.rate_limit_self('member_app', 1, 86400)
  );
CREATE POLICY apps_admin_read  ON member_applications FOR SELECT TO authenticated USING ((SELECT is_admin()));
CREATE POLICY apps_admin_upd   ON member_applications FOR UPDATE TO authenticated USING ((SELECT is_admin())) WITH CHECK ((SELECT is_admin()));

CREATE POLICY kids_self_read   ON children_registrations FOR SELECT TO authenticated USING (guardian_user_id = (SELECT app_user_id()));
CREATE POLICY kids_self_insert ON children_registrations FOR INSERT TO authenticated
  WITH CHECK (
    guardian_user_id = (SELECT app_user_id())
    AND status = 'pending'
    AND wagwe.rate_limit_self('children_reg', 5, 86400)
  );
CREATE POLICY kids_admin_read  ON children_registrations FOR SELECT TO authenticated USING ((SELECT is_admin()));
CREATE POLICY kids_admin_upd   ON children_registrations FOR UPDATE TO authenticated USING ((SELECT is_admin())) WITH CHECK ((SELECT is_admin()));

CREATE POLICY req_self_read   ON sermon_requests FOR SELECT TO authenticated USING (user_id = (SELECT app_user_id()));
CREATE POLICY req_self_insert ON sermon_requests FOR INSERT TO authenticated
  WITH CHECK (
    user_id = (SELECT app_user_id())
    AND status = 'pending'
    AND wagwe.rate_limit_self('sermon_req', 3, 86400)
  );
CREATE POLICY req_admin_read  ON sermon_requests FOR SELECT TO authenticated USING ((SELECT is_admin()));
CREATE POLICY req_admin_upd   ON sermon_requests FOR UPDATE TO authenticated USING ((SELECT is_admin())) WITH CHECK ((SELECT is_admin()));

-- -----------------------------------------------------------------------------
-- 18. POLICIES — MONEY
-- -----------------------------------------------------------------------------
CREATE POLICY don_self_read  ON donations FOR SELECT TO authenticated USING (user_id = (SELECT app_user_id()));
CREATE POLICY don_admin_read ON donations FOR SELECT TO authenticated USING ((SELECT is_admin()) AND target_type = 'church');
CREATE POLICY don_admin_ins  ON donations FOR INSERT TO authenticated
  WITH CHECK ((SELECT is_admin()) AND target_type = 'church' AND method IN ('paybill_manual', 'cash') AND recorded_by = (SELECT app_user_id()));
CREATE POLICY don_admin_upd  ON donations FOR UPDATE TO authenticated
  USING ((SELECT is_admin()) AND target_type = 'church' AND method <> 'stk')
  WITH CHECK (status = 'cancelled');

-- -----------------------------------------------------------------------------
-- 19. POLICIES — PLATFORM
-- -----------------------------------------------------------------------------
CREATE POLICY audit_admin_read       ON audit_log FOR SELECT TO authenticated USING ((SELECT is_admin()));
CREATE POLICY audit_archive_admin_read ON audit_log_archive FOR SELECT TO authenticated USING ((SELECT is_admin()));
CREATE POLICY rate_limits_no_client_read ON rate_limits FOR SELECT TO anon, authenticated USING (false);
CREATE POLICY rate_limits_admin_read ON rate_limits FOR SELECT TO authenticated USING ((SELECT is_admin()));
CREATE POLICY storage_gc_admin_read  ON storage_gc FOR SELECT TO authenticated USING ((SELECT is_admin()));

CREATE VIEW rate_limit_hits AS
  SELECT
    CASE
      WHEN key LIKE 'ip:%'    THEN 'ip:'    || regexp_replace(substr(key, 4), '(\d+)$', 'xxx')
      WHEN key LIKE 'phone:%' THEN 'phone:' || substr(regexp_replace(substr(key, 7), '\d{4}$', '****'), 1, 20)
      ELSE key
    END AS key_masked,
    window_start, window_secs, count, expires_at
  FROM rate_limits
  WHERE expires_at > now();
ALTER VIEW rate_limit_hits SET (security_invoker = true);
GRANT SELECT ON rate_limit_hits TO authenticated;

-- -----------------------------------------------------------------------------
-- 20. PRIVILEGES: nothing by default, then only what each role needs.
--     I let RLS decide which ROWS, and grants decide which COLUMNS.
-- -----------------------------------------------------------------------------
REVOKE ALL ON ALL TABLES IN SCHEMA wagwe FROM PUBLIC, anon, authenticated;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA wagwe FROM PUBLIC, anon, authenticated;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA wagwe FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA wagwe REVOKE ALL ON TABLES FROM PUBLIC, anon, authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA wagwe REVOKE ALL ON FUNCTIONS FROM PUBLIC, anon, authenticated;

GRANT USAGE ON SCHEMA wagwe TO anon, authenticated, service_role;
GRANT ALL ON ALL TABLES IN SCHEMA wagwe TO service_role;
GRANT ALL ON ALL SEQUENCES IN SCHEMA wagwe TO service_role;

-- The helper and admin functions
GRANT EXECUTE ON FUNCTION app_user_id(), is_admin(), is_member() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION admin_set_user_role(uuid, text), admin_set_user_active(uuid, boolean) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION rate_limit_self(text, integer, integer) TO authenticated, service_role;

-- Public content: visitors and signed-in users read these columns (never created_by)
GRANT SELECT (id, category, tag, title, body, image_url, posted_on, created_at, updated_at) ON announcements TO anon, authenticated;
GRANT SELECT (id, title, event_date, event_time, place, description, created_at, updated_at) ON events TO anon, authenticated;
GRANT SELECT (id, title, preacher, verse, sermon_date, youtube_url, created_at, updated_at) ON sermons TO anon, authenticated;
GRANT SELECT (id, title, song_type, lyrics, created_at, updated_at) ON songs TO anon, authenticated;
GRANT SELECT (id, church_slug, title, body, image_url, sort_order, created_at, updated_at) ON history_entries TO anon, authenticated;
GRANT SELECT (id, history_entry_id, url, storage_path, caption, sort_order, created_at) ON history_photos TO anon, authenticated;
GRANT SELECT (id, name, is_active, sort_order) ON funds TO anon, authenticated;
GRANT SELECT (id, brand, brand_sub, service_time, whatsapp_number, group_link, live_video_url, paybill_number, account_number, updated_at) ON site_settings TO anon, authenticated;
GRANT SELECT (id, title, description, album_date, sort_order, is_published, created_at) ON gallery_albums TO anon, authenticated;
GRANT SELECT (id, album_id, media_type, source, bucket, url, thumbnail_url, mime_type, duration_seconds, width, height,
              caption, alt_text, church_slug, taken_on, visibility, contains_children, sort_order, is_published, created_at)
  ON gallery_media TO anon;
GRANT SELECT (id, album_id, media_type, source, bucket, url, thumbnail_url, storage_path, mime_type, file_size_bytes, duration_seconds,
              width, height, caption, alt_text, church_slug, taken_on, visibility, contains_children, consent_confirmed, sort_order,
              is_published, created_at)
  ON gallery_media TO authenticated;

-- Administrators write content (RLS limits these to real admins; created_by is stamped by the database)
GRANT INSERT (category, tag, title, body, image_url, posted_on), UPDATE (category, tag, title, body, image_url, posted_on) ON announcements TO authenticated;
GRANT INSERT (title, event_date, event_time, place, description), UPDATE (title, event_date, event_time, place, description) ON events TO authenticated;
GRANT INSERT (title, preacher, verse, sermon_date, youtube_url), UPDATE (title, preacher, verse, sermon_date, youtube_url) ON sermons TO authenticated;
GRANT INSERT (title, song_type, lyrics), UPDATE (title, song_type, lyrics) ON songs TO authenticated;
GRANT INSERT (church_slug, title, body, image_url, sort_order), UPDATE (church_slug, title, body, image_url, sort_order) ON history_entries TO authenticated;
GRANT INSERT (history_entry_id, url, storage_path, caption, sort_order), UPDATE (history_entry_id, url, storage_path, caption, sort_order) ON history_photos TO authenticated;
GRANT INSERT (name, is_active, sort_order), UPDATE (name, is_active, sort_order) ON funds TO authenticated;
GRANT INSERT (title, description, album_date, sort_order, is_published), UPDATE (title, description, album_date, sort_order, is_published) ON gallery_albums TO authenticated;
GRANT INSERT (album_id, media_type, source, bucket, url, thumbnail_url, storage_path, mime_type, file_size_bytes, duration_seconds, width, height, caption, alt_text, church_slug, taken_on, visibility, contains_children, consent_confirmed, sort_order, is_published), UPDATE (album_id, media_type, source, bucket, url, thumbnail_url, storage_path, mime_type, file_size_bytes, duration_seconds, width, height, caption, alt_text, church_slug, taken_on, visibility, contains_children, consent_confirmed, sort_order, is_published) ON gallery_media TO authenticated;
GRANT DELETE ON announcements, events, sermons, songs, history_entries, history_photos, gallery_albums, gallery_media TO authenticated;
GRANT UPDATE (brand, brand_sub, service_time, whatsapp_number, group_link, live_video_url, paybill_number, account_number) ON site_settings TO authenticated;

-- Accounts: a user edits only name and phone. Roles change only through admin_set_user_role().
GRANT SELECT (id, full_name, phone_254, role, is_active, created_at, updated_at) ON profiles TO authenticated;
GRANT UPDATE (full_name, phone_254) ON profiles TO authenticated;

-- Applications and requests
GRANT SELECT ON member_applications, children_registrations, sermon_requests TO authenticated;
GRANT INSERT (user_id, full_name, phone_254, email, diocese, pastorate, church, is_baptised) ON member_applications TO authenticated;
GRANT INSERT (guardian_user_id, child_name, date_of_birth, guardian_name, guardian_phone_254, diocese, pastorate, church, is_baptised) ON children_registrations TO authenticated;
GRANT INSERT (user_id, requested_date, message) ON sermon_requests TO authenticated;
GRANT UPDATE (status, rejection_reason) ON member_applications, children_registrations TO authenticated;
GRANT UPDATE (status) ON sermon_requests TO authenticated;

-- Donations: people see their own; admins record manual gifts and cancel mistakes.
-- I created M-Pesa donations only through the Edge Function (service_role).
GRANT SELECT (id, target_type, fund_id, amount_kes, phone_254, donor_name, note, method, status, mpesa_receipt,
              failure_reason, recorded_by, completed_at, created_at, user_id) ON donations TO authenticated;
GRANT INSERT (target_type, fund_id, amount_kes, phone_254, donor_name, note, method, status, mpesa_receipt, recorded_by, completed_at, created_at)
  ON donations TO authenticated;
GRANT UPDATE (status) ON donations TO authenticated;

-- Platform tables: admins only (RLS), read only
GRANT SELECT ON audit_log, audit_log_archive, storage_gc, rate_limits TO authenticated;
GRANT SELECT ON rate_limit_hits TO authenticated;

-- -----------------------------------------------------------------------------
-- 21. STARTING DATA
-- -----------------------------------------------------------------------------
INSERT INTO funds (name, sort_order) VALUES
  ('Kunyri-Kendi', 1), ('Church development', 2), ('Ruwe', 3), ('Children welfare', 4);

INSERT INTO site_settings (id, paybill_number, account_number) VALUES (1, '522522', '1343374715');

-- -----------------------------------------------------------------------------
-- 22. SELF-CHECKS
-- -----------------------------------------------------------------------------
DO $check$
DECLARE bad text;
BEGIN
  -- I want RLS on every table. If I forget one, the whole migration fails.
  SELECT string_agg(c.relname, ', ') INTO bad
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'wagwe' AND c.relkind = 'r' AND NOT c.relrowsecurity
     AND c.relname <> 'schema_migrations';
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'RLS missing on: %', bad; END IF;

  -- I want the extensions present.
  IF NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    RAISE EXCEPTION 'pg_cron is not installed.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_net') THEN
    RAISE EXCEPTION 'pg_net is not installed.';
  END IF;

  -- I want all five jobs scheduled.
  IF (SELECT count(*) FROM cron.job WHERE jobname IN (
        'wagwe_reconcile_donations','wagwe_archive_audit_log','wagwe_purge_rate_limits',
        'wagwe_storage_gc','wagwe_storage_gc_purge')) <> 5 THEN
    RAISE EXCEPTION 'One or more wagwe cron jobs are not scheduled.';
  END IF;

  -- I want both buckets present, and gallery-private must be private.
  IF NOT EXISTS (SELECT 1 FROM storage.buckets WHERE id = 'gallery') THEN
    RAISE EXCEPTION 'Bucket "gallery" is missing.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM storage.buckets WHERE id = 'gallery-private' AND NOT public) THEN
    RAISE EXCEPTION 'Bucket "gallery-private" is missing or is public.';
  END IF;

  -- I want all my storage policies attached.
  IF (SELECT count(*) FROM pg_policies WHERE schemaname='storage' AND tablename='objects'
        AND policyname LIKE 'wagwe_gallery_%') <> 5 THEN
    RAISE EXCEPTION 'wagwe_gallery_* storage policies incomplete.';
  END IF;
  IF (SELECT count(*) FROM pg_policies WHERE schemaname='storage' AND tablename='objects'
        AND policyname LIKE 'wagwe_private_%') <> 5 THEN
    RAISE EXCEPTION 'wagwe_private_* storage policies incomplete.';
  END IF;

  -- I want the three non-money inserts to actually call rate_limit_self.
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='wagwe' AND tablename='member_applications'
                  AND policyname='apps_self_insert' AND with_check LIKE '%rate_limit_self%') THEN
    RAISE EXCEPTION 'member_applications insert is not rate-limited.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='wagwe' AND tablename='children_registrations'
                  AND policyname='kids_self_insert' AND with_check LIKE '%rate_limit_self%') THEN
    RAISE EXCEPTION 'children_registrations insert is not rate-limited.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_policies WHERE schemaname='wagwe' AND tablename='sermon_requests'
                  AND policyname='req_self_insert' AND with_check LIKE '%rate_limit_self%') THEN
    RAISE EXCEPTION 'sermon_requests insert is not rate-limited.';
  END IF;

  -- I want PUBLIC to have no table access at all.
  SELECT string_agg(c.relname, ', ') INTO bad
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'wagwe' AND c.relkind IN ('r', 'v')
     AND has_table_privilege('public', c.oid, 'SELECT,INSERT,UPDATE,DELETE,TRUNCATE');
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'PUBLIC has table access on: %', bad; END IF;

  -- I want visitors to have no way to read private tables.
  SELECT string_agg(c.relname, ', ') INTO bad
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'wagwe' AND c.relkind = 'r'
     AND c.relname IN ('profiles','donations','member_applications','children_registrations','sermon_requests','audit_log','audit_log_archive','rate_limits','storage_gc')
     AND has_any_column_privilege('anon', c.oid, 'SELECT,INSERT,UPDATE');
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'Visitors (anon) can reach: %', bad; END IF;

  -- I want the payment and rate-limit functions to be service_role only.
  IF has_function_privilege('authenticated', 'wagwe.rate_limit_hit(text,integer,integer)', 'EXECUTE')
     OR has_function_privilege('anon', 'wagwe.rate_limit_hit(text,integer,integer)', 'EXECUTE') THEN
    RAISE EXCEPTION 'rate_limit_hit must be service_role only.';
  END IF;
  IF has_function_privilege('authenticated', 'wagwe.settle_donation(text,integer,text,integer,text)', 'EXECUTE')
     OR has_function_privilege('anon', 'wagwe.create_pending_donation(text,bigint,integer,text,text,text,uuid,text)', 'EXECUTE') THEN
    RAISE EXCEPTION 'The payment functions must be service_role only.';
  END IF;

  -- I want nothing in wagwe to be executable by PUBLIC.
  SELECT string_agg(p.proname, ', ') INTO bad
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'wagwe' AND has_function_privilege('public', p.oid, 'EXECUTE');
  IF bad IS NOT NULL THEN RAISE EXCEPTION 'PUBLIC can execute: %', bad; END IF;
END
$check$;

INSERT INTO schema_migrations (version) VALUES ('0001_wagwe_production');

COMMIT;

-- =============================================================================
-- POST-DEPLOY STEPS (once, in the Supabase dashboard)
--
-- 1. I expose the schema. Project Settings -> API -> "Exposed schemas": add
--    wagwe (the website calls supabase.schema('wagwe')). I keep "public" off
--    the list unless I use it for something else.
--
-- 2. I put the Vault secrets in place for the Storage clean-up job. I never
--    put the service key in a database setting or in any web page:
--      select vault.create_secret('https://<project-ref>.supabase.co', 'wagwe_supabase_url');
--      select vault.create_secret('<service_role key>', 'wagwe_service_role_key');
--
-- 3. I create the first admin. Sign up through the site, then in the SQL editor:
--      update wagwe.profiles set role = 'admin'
--       where id = (select id from auth.users where email = 'first-admin@example.org');
--    After that, admins promote others with wagwe.admin_set_user_role(uuid, text).
--
-- 4. I tune auth settings in Authentication: custom SMTP, email confirmation ON,
--    CAPTCHA ON, lower the sign-up and sign-in rate limits, minimum password
--    length 10, leaked-password protection ON, and two-step sign-in for admins.
--
-- 5. I write the M-Pesa Edge Function. It calls only these functions, as
--    service_role:
--      wagwe.create_pending_donation(target, fund, amount, phone, name, note, user, ip)
--      wagwe.set_donation_checkout(id, merchant_request_id, checkout_request_id)
--      wagwe.settle_donation(checkout_request_id, result_code, receipt, amount, failure)
--    The function must also: verify the caller's JWT, take the IP from the request,
--    accept the callback only from Safaricom's addresses with an unguessable path,
--    and keep the Daraja keys in Edge Function secrets.
--
-- 6. I confirm the jobs:  select jobname, schedule, active from cron.job where jobname like 'wagwe_%';
--    Then I run the Security Advisor and fix anything it lists.
-- =============================================================================