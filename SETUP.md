# Wagwe Pastorate — Complete Setup & Operations Guide

This is the complete, step-by-step guide for setting up, verifying, and deploying **Wagwe Pastorate** from scratch.
For a high-level overview, see [README.md](README.md).

---

## 1. Architecture & Security Overview

Before running commands, here is how the system is structured:

- **Frontend & API (`Next.js App Router`):**
  - Public pages: [src/app/(public)/page.tsx](src/app/(public)/page.tsx) (`/`), [src/app/(public)/give/page.tsx](src/app/(public)/give/page.tsx) (`/give`), [src/app/(public)/register/page.tsx](src/app/(public)/register/page.tsx) (`/register`).
  - Admin workspace: [src/app/admin/layout.tsx](src/app/admin/layout.tsx) & [src/app/admin/page.tsx](src/app/admin/page.tsx) (`/admin`), with sign-in at [src/app/login/page.tsx](src/app/login/page.tsx) (`/login`).
  - Session refresh: [src/proxy.ts](src/proxy.ts) (`@supabase/ssr` cookie refresh on every request).
- **Routed Public Submissions (`/api/*`):**
  - `anon` has **no** `INSERT` or `SELECT` privileges on `wagwe.donations`, `wagwe.member_applications`, or `wagwe.children_registrations`.
  - All public writes go through Next.js Route Handlers using Zod validation, phone-based rate limiting, and [src/lib/supabase/admin.ts](src/lib/supabase/admin.ts) (`service_role`):
    - [src/app/api/mpesa/initiate/route.ts](src/app/api/mpesa/initiate/route.ts)
    - [src/app/api/mpesa/status/route.ts](src/app/api/mpesa/status/route.ts)
    - [src/app/api/members/apply/route.ts](src/app/api/members/apply/route.ts)
    - [src/app/api/welfare/register/route.ts](src/app/api/welfare/register/route.ts)
  - [eslint.config.mjs](eslint.config.mjs) enforces `no-restricted-imports` so `admin.ts` cannot be imported outside `src/app/api/**`.
- **Audit Trail:**
  - [src/lib/audit.ts](src/lib/audit.ts) calls `wagwe.log_audit(...)` for admin actions and system actors (`system:mpesa-initiate`, `system:mpesa-callback`).

---

## 2. Prerequisites

- **Node.js** (v20+) & **pnpm** (`npm install -g pnpm`)
- A **Supabase** account (https://supabase.com)
- A **Safaricom Daraja** developer account (https://developer.safaricom.co.ke)
- A **Vercel** account (https://vercel.com)

---

## 3. Local Project Setup

1. **Clone and install dependencies:**
   ```bash
   git clone <your-repo-url>
   cd Wagwe-pastorate
   pnpm install
   ```
2. **Create `.env.local` from [.env.example](.env.example):**
   ```bash
   cp .env.example .env.local
   ```
   *(`.env.local` is gitignored via [.gitignore](.gitignore).)*

---

## 4. Supabase Setup

### 4.1 Create Project & Copy API Keys
1. Create a new project in **Supabase Dashboard**.
2. Go to **Project Settings → API Keys** and copy:
   - **Project URL** → `NEXT_PUBLIC_SUPABASE_URL`
   - **Publishable / Anon key** → `NEXT_PUBLIC_SUPABASE_ANON_KEY`
   - **Secret / Service Role key** → `SUPABASE_SERVICE_ROLE_KEY` *(server-only; never expose to the browser)*.

### 4.2 Run Database Migrations (In Exact Order)
Open **Supabase Dashboard → SQL Editor** and run each file in `supabase/migrations/`:

1. **[supabase/migrations/0001_wagwe_v1.sql](supabase/migrations/0001_wagwe_v1.sql)**
   - Creates the `wagwe` schema, `wagwe.is_admin()`, all v1 tables (`profiles`, `site_settings`, `announcements`, `events`, `funds`, `donations`, `member_applications`, `children_registrations`, `audit_log`), RLS policies, and initial seed rows (`site_settings` and `funds`).
   - Enforces `UNIQUE` constraints on `mpesa_checkout_request_id` and `mpesa_receipt_number` for idempotent M-Pesa callbacks.
   - Revokes `UPDATE` and `DELETE` on `wagwe.audit_log` from `PUBLIC`, `anon`, and `authenticated`.
2. **[supabase/migrations/0002_wagwe_grants.sql](supabase/migrations/0002_wagwe_grants.sql)**
   - Grants `USAGE ON SCHEMA wagwe` and `SELECT` on public tables (`site_settings`, `announcements`, `events`, `funds`) to `anon`/`authenticated`, while keeping sensitive tables restricted.
3. **[supabase/migrations/0003_audit_log_rpc.sql](supabase/migrations/0003_audit_log_rpc.sql)**
   - Adds `actor_label` and `wagwe.log_audit(...)` (`SECURITY DEFINER`) for admin and system-actor audit logging.

### 4.3 Expose the `wagwe` Schema
1. Go to **Supabase Dashboard → Integrations → Data API → Settings**.
2. Under **Exposed schemas**, add `wagwe` and click **Save**.

### 4.4 Verify `anon` RLS & Grants (Optional Sanity Check)
```bash
# Should return seeded settings rows:
curl -s -H "apikey: <NEXT_PUBLIC_SUPABASE_ANON_KEY>" -H "Accept-Profile: wagwe" \
  "https://<project-ref>.supabase.co/rest/v1/site_settings?select=key,value"

# Should return 42501 permission denied:
curl -s -H "apikey: <NEXT_PUBLIC_SUPABASE_ANON_KEY>" -H "Accept-Profile: wagwe" \
  "https://<project-ref>.supabase.co/rest/v1/donations?select=*"
```

### 4.5 Create the First Admin User
1. Go to **Supabase Dashboard → Authentication → Users → Add user → Create new user**.
2. Enter the admin's email and password, check **Auto Confirm User**, and create the user.
3. Copy the user's **UID** and run in **SQL Editor**:
   ```sql
   INSERT INTO wagwe.profiles (id, role, full_name)
   VALUES ('<USER_UID>', 'admin', 'Pastorate Admin')
   ON CONFLICT (id) DO UPDATE SET role = 'admin';
   ```

---

## 5. Safaricom Daraja (M-Pesa) & Edge Function Setup

### 5.1 Deploy `mpesa-callback` Edge Function
The webhook handler lives at [supabase/functions/mpesa-callback/index.ts](supabase/functions/mpesa-callback/index.ts).

1. Authenticate the Supabase CLI:
   ```bash
   npx supabase login
   ```
2. Generate a random callback secret and set it on Supabase:
   ```bash
   npx supabase secrets set MPESA_CALLBACK_SECRET=$(openssl rand -hex 24) --project-ref <your-project-ref>
   ```
3. Deploy the Edge Function with `--no-verify-jwt` (Safaricom does not send a Supabase JWT):
   ```bash
   npx supabase functions deploy mpesa-callback --project-ref <your-project-ref> --no-verify-jwt
   ```
4. Your callback URL is:
   ```text
   https://<your-project-ref>.supabase.co/functions/v1/mpesa-callback?token=<your-MPESA_CALLBACK_SECRET>
   ```

### 5.2 Get Daraja Credentials
1. Log in to **https://developer.safaricom.co.ke** → **My Apps** → **Create a New App** (enable **Lipa Na M-Pesa Sandbox** for testing).
2. Copy **Consumer Key** and **Consumer Secret**.
3. From **APIs → M-Pesa Express (STK Push)**, note your **BusinessShortCode** (sandbox: `174379`) and **Passkey**.

### 5.3 Complete `.env.local`
```env
NEXT_PUBLIC_SUPABASE_URL=https://<your-project-ref>.supabase.co
NEXT_PUBLIC_SUPABASE_ANON_KEY=<your-publishable-key>
SUPABASE_SERVICE_ROLE_KEY=<your-secret-key>

MPESA_BASE_URL=https://sandbox.safaricom.co.ke
MPESA_CONSUMER_KEY=<your-consumer-key>
MPESA_CONSUMER_SECRET=<your-consumer-secret>
MPESA_SHORTCODE=174379
MPESA_PASSKEY=<your-passkey>
MPESA_CALLBACK_URL=https://<your-project-ref>.supabase.co/functions/v1/mpesa-callback?token=<your-MPESA_CALLBACK_SECRET>
```
*(For production, set `MPESA_BASE_URL=https://api.safaricom.co.ke` and use your live shortcode, passkey, and app keys.)*

---

## 6. Local Verification & Troubleshooting

1. **Start the dev server:**
   ```bash
   pnpm dev
   ```
2. **Test all routes:**
   - `/` — Home (live `site_settings`, `announcements`, `events`)
   - `/give` — M-Pesa STK Push (use `254708374149` or a 12-digit Safaricom number `2547XXXXXXXX`)
   - `/register` — Member application & children's welfare registration
   - `/login` → `/admin` — Admin workspace (unauthenticated visits to `/admin` redirect `307` to `/login`; non-admin authenticated users redirect `307` to `/`)
3. **Run typecheck & tests:**
   ```bash
   pnpm exec tsc --noEmit
   pnpm test
   ```
4. **Common issues:**
   - `400 Invalid request` on `/give`: Ensure the phone number is 12 digits (`2547XXXXXXXX`).
   - `UND_ERR_CONNECT_TIMEOUT` to `sandbox.safaricom.co.ke:443`: Safaricom's sandbox can be slow or blocked by some VPNs—retry or disable VPN.

---

## 7. Vercel Deployment

1. Push your code to GitHub (`.env.local` is gitignored).
2. Go to **https://vercel.com/new** and import your GitHub repository.
3. Confirm **Framework Preset** is **Next.js** (also configured in [vercel.json](vercel.json), which includes HTTP security headers).
4. In **Project Settings → Git**, ensure **Production Branch** matches the branch you push to (`main` or `development`).
5. Under **Environment Variables**, add all 9 variables from `.env.local`.
6. Click **Deploy**.
