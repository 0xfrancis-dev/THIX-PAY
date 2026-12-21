-- THIX PAY upgrade: support ticket storage
-- Run this in Supabase SQL Editor after the original schema.sql.
create table if not exists public.support_tickets (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  subject text not null check (length(trim(subject)) between 3 and 160),
  message text not null check (length(trim(message)) between 5 and 5000),
  status text not null default 'open' check (status in ('open','in_review','resolved','closed')),
  admin_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.support_tickets enable row level security;
drop policy if exists "support ticket owner create" on public.support_tickets;
create policy "support ticket owner create" on public.support_tickets
  for insert with check (user_id = auth.uid());
drop policy if exists "support ticket owner read" on public.support_tickets;
create policy "support ticket owner read" on public.support_tickets
  for select using (user_id = auth.uid() or public.is_admin());
drop policy if exists "support ticket admin manage" on public.support_tickets;
create policy "support ticket admin manage" on public.support_tickets
  for update using (public.is_admin()) with check (public.is_admin());

-- THIX ID purchase and activation workflow (fixed price: NGN 6,500)
create table if not exists public.thix_id_orders (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  price numeric(12,2) not null default 6500 check (price = 6500),
  payment_reference text not null check (length(trim(payment_reference)) between 4 and 120),
  status text not null default 'pending' check (status in ('pending','active','rejected')),
  thix_id text unique,
  reviewed_at timestamptz,
  created_at timestamptz not null default now(),
  constraint active_order_requires_id check (status <> 'active' or (thix_id is not null and length(trim(thix_id)) > 0))
);
create index if not exists thix_id_orders_user_created_idx
  on public.thix_id_orders(user_id, created_at desc);
create index if not exists thix_id_orders_status_idx
  on public.thix_id_orders(status, created_at desc);

alter table public.thix_id_orders enable row level security;
drop policy if exists "thix id owner create pending" on public.thix_id_orders;
create policy "thix id owner create pending" on public.thix_id_orders
  for insert to authenticated
  with check (user_id = auth.uid() and status = 'pending' and thix_id is null and price = 6500);
drop policy if exists "thix id owner read or admin" on public.thix_id_orders;
create policy "thix id owner read or admin" on public.thix_id_orders
  for select to authenticated
  using (user_id = auth.uid() or public.is_admin());
drop policy if exists "thix id admin activate" on public.thix_id_orders;
create policy "thix id admin activate" on public.thix_id_orders
  for update to authenticated
  using (public.is_admin())
  with check (public.is_admin());

-- THIX PAY: payment proof, generated THIX ID activation, and configurable claim reward
-- Run after the existing schema.sql and previous THIX ID upgrade.sql.
-- Review the bank account details entered in the Admin Dashboard before sharing payment instructions.

-- 1) Order status + receipt path + profile activation flag
ALTER TABLE public.thix_id_orders
  ADD COLUMN IF NOT EXISTS proof_path text;
ALTER TABLE public.thix_id_orders
  DROP CONSTRAINT IF EXISTS thix_id_orders_status_check;
ALTER TABLE public.thix_id_orders
  ADD CONSTRAINT thix_id_orders_status_check
  CHECK (status IN ('pending','issued','active','rejected'));
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS thix_id_active boolean NOT NULL DEFAULT false;
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS account_status text NOT NULL DEFAULT 'pending_thix_id'
  CHECK (account_status IN ('pending_thix_id','activated','suspended'));

-- Preserve activation for THIX IDs that were already approved before this upgrade.
UPDATE public.profiles p SET thix_id_active=true,
  account_status=CASE WHEN p.account_status='suspended' THEN 'suspended' ELSE 'activated' END
WHERE EXISTS (SELECT 1 FROM public.thix_id_orders o
  WHERE o.user_id=p.id AND o.status='active' AND o.thix_id IS NOT NULL);

-- 2) Admin-configurable bank details shown on Buy THIX ID page
CREATE TABLE IF NOT EXISTS public.thix_payment_settings (
  id integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  bank_name text NOT NULL DEFAULT '',
  account_name text NOT NULL DEFAULT '',
  account_number text NOT NULL DEFAULT '',
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.thix_payment_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "thix payment details read by signed in users" ON public.thix_payment_settings;
CREATE POLICY "thix payment details read by signed in users"
  ON public.thix_payment_settings FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS "thix payment details admin manage" ON public.thix_payment_settings;
CREATE POLICY "thix payment details admin manage"
  ON public.thix_payment_settings FOR ALL TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());
GRANT SELECT, INSERT, UPDATE ON public.thix_payment_settings TO authenticated;

-- 3) Private receipt bucket. Users can upload only into their own UUID folder.
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('thix-payment-proofs','thix-payment-proofs',false,5242880,
        ARRAY['image/jpeg','image/png','image/webp','application/pdf'])
ON CONFLICT (id) DO UPDATE SET public=false, file_size_limit=5242880,
  allowed_mime_types=ARRAY['image/jpeg','image/png','image/webp','application/pdf'];
DROP POLICY IF EXISTS "users upload own thix payment proof" ON storage.objects;
CREATE POLICY "users upload own thix payment proof" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (bucket_id='thix-payment-proofs' AND (storage.foldername(name))[1]=auth.uid()::text);
DROP POLICY IF EXISTS "users read own thix payment proof or admin" ON storage.objects;
CREATE POLICY "users read own thix payment proof or admin" ON storage.objects
  FOR SELECT TO authenticated
  USING (bucket_id='thix-payment-proofs' AND ((storage.foldername(name))[1]=auth.uid()::text OR public.is_admin()));
DROP POLICY IF EXISTS "users delete own unsubmitted thix proof" ON storage.objects;
CREATE POLICY "users delete own unsubmitted thix proof" ON storage.objects
  FOR DELETE TO authenticated
  USING (bucket_id='thix-payment-proofs'
    AND (storage.foldername(name))[1]=auth.uid()::text
    AND NOT EXISTS (SELECT 1 FROM public.thix_id_orders o WHERE o.proof_path=name));

-- Customer sessions cannot self-activate by updating their own profile row.
CREATE OR REPLACE FUNCTION public.protect_thix_activation_fields()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
  IF (NEW.thix_id_active IS DISTINCT FROM OLD.thix_id_active
      OR NEW.account_status IS DISTINCT FROM OLD.account_status)
     AND NOT public.is_admin()
     AND coalesce(current_setting('app.thix_activation_rpc',true),'') <> 'yes' THEN
    RAISE EXCEPTION 'THIX ID activation can only be changed by the verified activation process';
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS protect_thix_activation_fields_trigger ON public.profiles;
CREATE TRIGGER protect_thix_activation_fields_trigger
  BEFORE UPDATE ON public.profiles FOR EACH ROW
  EXECUTE FUNCTION public.protect_thix_activation_fields();

-- 4) Claim settings + immutable claim history
CREATE TABLE IF NOT EXISTS public.thix_claim_settings (
  id integer PRIMARY KEY DEFAULT 1 CHECK (id=1),
  amount numeric(12,2) NOT NULL DEFAULT 35000 CHECK (amount >= 0),
  cooldown_seconds integer NOT NULL DEFAULT 86400 CHECK (cooldown_seconds BETWEEN 3600 AND 31536000),
  updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO public.thix_claim_settings(id,amount,cooldown_seconds)
VALUES (1,35000,86400) ON CONFLICT (id) DO NOTHING;
ALTER TABLE public.thix_claim_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "signed in users read claim settings" ON public.thix_claim_settings;
CREATE POLICY "signed in users read claim settings" ON public.thix_claim_settings
  FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS "admins manage claim settings" ON public.thix_claim_settings;
CREATE POLICY "admins manage claim settings" ON public.thix_claim_settings
  FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
GRANT SELECT, INSERT, UPDATE ON public.thix_claim_settings TO authenticated;

CREATE TABLE IF NOT EXISTS public.thix_claims (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  amount numeric(12,2) NOT NULL CHECK (amount >= 0),
  claimed_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS thix_claims_user_time_idx
  ON public.thix_claims(user_id, claimed_at DESC);
ALTER TABLE public.thix_claims ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "users read own claims or admin" ON public.thix_claims;
CREATE POLICY "users read own claims or admin" ON public.thix_claims
  FOR SELECT TO authenticated USING (user_id=auth.uid() OR public.is_admin());
GRANT SELECT ON public.thix_claims TO authenticated;

-- 5) Admin approves a receipt and the database generates a random, unique THIX ID.
CREATE OR REPLACE FUNCTION public.admin_issue_thix_id(p_order_id uuid)
RETURNS public.thix_id_orders
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_order public.thix_id_orders%ROWTYPE; v_code text;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Administrator access required';
  END IF;
  SELECT * INTO v_order FROM public.thix_id_orders WHERE id=p_order_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'THIX ID order not found'; END IF;
  IF v_order.status <> 'pending' THEN RAISE EXCEPTION 'This order has already been reviewed'; END IF;
  IF v_order.proof_path IS NULL THEN RAISE EXCEPTION 'Payment receipt is missing'; END IF;
  v_code := 'THIX-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,12));
  UPDATE public.thix_id_orders
    SET status='issued', thix_id=v_code, reviewed_at=now()
    WHERE id=p_order_id RETURNING * INTO v_order;
  INSERT INTO public.notifications(user_id,title,body)
    VALUES(v_order.user_id,'Your THIX ID is ready',
      'Your payment was approved. Your THIX ID is ' || v_code || '. Open Buy THIX ID and paste it into the activation field.');
  INSERT INTO public.audit_logs(actor_id,action,target_type,target_id,details)
    VALUES(auth.uid(),'thix_id_issued','thix_id_order',p_order_id::text,jsonb_build_object('user_id',v_order.user_id));
  RETURN v_order;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_issue_thix_id(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_issue_thix_id(uuid) TO authenticated;

-- 6) Customer must paste the issued ID. Activation is server-verified and single-use.
CREATE OR REPLACE FUNCTION public.verify_thix_id_activation(p_thix_id text)
RETURNS public.thix_id_orders
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_order public.thix_id_orders%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in is required'; END IF;
  SELECT * INTO v_order FROM public.thix_id_orders
   WHERE user_id=auth.uid() AND upper(thix_id)=upper(trim(p_thix_id)) FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'THIX ID is invalid or does not belong to this account'; END IF;
  IF v_order.status='active' THEN RETURN v_order; END IF;
  IF v_order.status<>'issued' THEN RAISE EXCEPTION 'This THIX ID has not been issued or is not available'; END IF;
  UPDATE public.thix_id_orders SET status='active' WHERE id=v_order.id RETURNING * INTO v_order;
  PERFORM set_config('app.thix_activation_rpc','yes',true);
  UPDATE public.profiles SET thix_id_active=true, account_status='activated' WHERE id=auth.uid();
  INSERT INTO public.notifications(user_id,title,body)
    VALUES(auth.uid(),'THIX ID activated','Your THIX ID has been verified. Your account is now activated and withdrawal access is enabled.');
  RETURN v_order;
END;
$$;
REVOKE ALL ON FUNCTION public.verify_thix_id_activation(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.verify_thix_id_activation(text) TO authenticated;

-- 7) Claim RPC: enforces activation and cooldown atomically, then credits wallet + ledger.
CREATE OR REPLACE FUNCTION public.claim_thix_reward()
RETURNS numeric
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_settings public.thix_claim_settings%ROWTYPE; v_last timestamptz; v_wallet public.wallets%ROWTYPE; v_ref text;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in is required'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id=auth.uid() AND thix_id_active=true AND account_status='activated') THEN
    RAISE EXCEPTION 'Activate your THIX ID before claiming rewards';
  END IF;
  SELECT * INTO v_settings FROM public.thix_claim_settings WHERE id=1;
  IF NOT FOUND THEN RAISE EXCEPTION 'Claim settings are not configured'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(auth.uid()::text,0));
  SELECT claimed_at INTO v_last FROM public.thix_claims WHERE user_id=auth.uid() ORDER BY claimed_at DESC LIMIT 1;
  IF v_last IS NOT NULL AND now() < v_last + make_interval(secs=>v_settings.cooldown_seconds) THEN
    RAISE EXCEPTION 'Claim cooldown is still active';
  END IF;
  INSERT INTO public.thix_claims(user_id,amount) VALUES(auth.uid(),v_settings.amount);
  UPDATE public.wallets SET available=available+v_settings.amount,updated_at=now()
    WHERE user_id=auth.uid() RETURNING * INTO v_wallet;
  IF NOT FOUND THEN RAISE EXCEPTION 'Wallet not found'; END IF;
  v_ref := 'CL-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,12));
  INSERT INTO public.transactions(user_id,reference,kind,description,amount,status)
    VALUES(auth.uid(),v_ref,'credit','THIX PAY reward claim',v_settings.amount,'completed');
  INSERT INTO public.notifications(user_id,title,body)
    VALUES(auth.uid(),'Reward claimed','Your reward of ₦' || v_settings.amount::text || ' has been credited to your available balance.');
  RETURN v_settings.amount;
END;
$$;
REVOKE ALL ON FUNCTION public.claim_thix_reward() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.claim_thix_reward() TO authenticated;

-- 8) Prevent withdrawal RPCs from being used before THIX ID activation.
CREATE OR REPLACE FUNCTION public.require_activated_thix_id_for_withdrawal()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id=NEW.user_id AND thix_id_active=true AND account_status='activated') THEN
    RAISE EXCEPTION 'Activate your THIX ID before requesting a withdrawal';
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS require_activated_thix_id_before_withdrawal ON public.withdrawal_requests;
CREATE TRIGGER require_activated_thix_id_before_withdrawal
  BEFORE INSERT ON public.withdrawal_requests
  FOR EACH ROW EXECUTE FUNCTION public.require_activated_thix_id_for_withdrawal();

-- 9) Explicit table grants (RLS above remains the row-level gate).
GRANT SELECT, INSERT ON public.thix_id_orders TO authenticated;
GRANT SELECT ON public.thix_claims TO authenticated;

DROP POLICY IF EXISTS "thix id owner create pending" ON public.thix_id_orders;
CREATE POLICY "thix id owner create pending" ON public.thix_id_orders
  FOR INSERT TO authenticated WITH CHECK (
    user_id=auth.uid() AND status='pending' AND thix_id IS NULL AND price=6500
    AND proof_path IS NOT NULL AND (storage.foldername(proof_path))[1]=auth.uid()::text
  );
