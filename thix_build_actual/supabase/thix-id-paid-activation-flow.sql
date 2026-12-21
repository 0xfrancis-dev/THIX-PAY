-- THIX PAY: second-stage THIX ID activation payment and strict withdrawal ID gate.
-- Run once in the Supabase SQL Editor after the existing THIX PAY schema migrations.

CREATE TABLE IF NOT EXISTS public.thix_id_activation_payment_settings (
  id integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  amount numeric(12,2) NOT NULL DEFAULT 0 CHECK (amount >= 0),
  bank_name text NOT NULL DEFAULT '',
  account_name text NOT NULL DEFAULT '',
  account_number text NOT NULL DEFAULT '',
  updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO public.thix_id_activation_payment_settings(id,amount,bank_name,account_name,account_number)
VALUES (1,0,'','','') ON CONFLICT (id) DO NOTHING;
ALTER TABLE public.thix_id_activation_payment_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "signed in read thix id activation payment settings" ON public.thix_id_activation_payment_settings;
CREATE POLICY "signed in read thix id activation payment settings"
 ON public.thix_id_activation_payment_settings FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS "admins manage thix id activation payment settings" ON public.thix_id_activation_payment_settings;
CREATE POLICY "admins manage thix id activation payment settings"
 ON public.thix_id_activation_payment_settings FOR ALL TO authenticated
 USING (public.is_admin()) WITH CHECK (public.is_admin());
GRANT SELECT, INSERT, UPDATE ON public.thix_id_activation_payment_settings TO authenticated;

CREATE TABLE IF NOT EXISTS public.thix_id_activation_payments (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
 thix_id text NOT NULL,
 amount numeric(12,2) NOT NULL CHECK (amount >= 0),
 payment_reference text NOT NULL,
 proof_path text NOT NULL,
 status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected')),
 admin_note text,
 created_at timestamptz NOT NULL DEFAULT now(),
 reviewed_at timestamptz
);
CREATE INDEX IF NOT EXISTS thix_id_activation_payments_user_created_idx
 ON public.thix_id_activation_payments(user_id,created_at DESC);
CREATE UNIQUE INDEX IF NOT EXISTS thix_id_activation_payments_one_live_per_id_idx
 ON public.thix_id_activation_payments(user_id,upper(thix_id))
 WHERE status IN ('pending','approved');
ALTER TABLE public.thix_id_activation_payments ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "users create own activation payment" ON public.thix_id_activation_payments;
CREATE POLICY "users create own activation payment" ON public.thix_id_activation_payments
 FOR INSERT TO authenticated WITH CHECK (
  user_id=auth.uid() AND status='pending' AND reviewed_at IS NULL
  AND (storage.foldername(proof_path))[1]=auth.uid()::text
  AND EXISTS (SELECT 1 FROM public.thix_id_orders o
   WHERE o.user_id=auth.uid() AND upper(o.thix_id)=upper(thix_id_activation_payments.thix_id) AND o.status='issued')
  AND EXISTS (SELECT 1 FROM public.thix_id_activation_payment_settings s
   WHERE s.id=1 AND s.amount=thix_id_activation_payments.amount)
 );
DROP POLICY IF EXISTS "users read own activation payment or admin" ON public.thix_id_activation_payments;
CREATE POLICY "users read own activation payment or admin" ON public.thix_id_activation_payments
 FOR SELECT TO authenticated USING (user_id=auth.uid() OR public.is_admin());
GRANT SELECT, INSERT ON public.thix_id_activation_payments TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_approve_thix_id_activation_payment(p_payment_id uuid)
RETURNS public.thix_id_activation_payments
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_payment public.thix_id_activation_payments%ROWTYPE;
BEGIN
 IF auth.uid() IS NULL OR NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
 SELECT * INTO v_payment FROM public.thix_id_activation_payments WHERE id=p_payment_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Activation payment not found'; END IF;
 IF v_payment.status <> 'pending' THEN RAISE EXCEPTION 'This activation payment has already been reviewed'; END IF;
 UPDATE public.thix_id_activation_payments SET status='approved',reviewed_at=now()
  WHERE id=p_payment_id RETURNING * INTO v_payment;
 INSERT INTO public.notifications(user_id,title,body)
  VALUES(v_payment.user_id,'THIX ID activation payment approved','Your activation fee has been approved. Open Buy THIX ID, enter your issued THIX ID and activate it.');
 RETURN v_payment;
END; $$;
REVOKE ALL ON FUNCTION public.admin_approve_thix_id_activation_payment(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_approve_thix_id_activation_payment(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_reject_thix_id_activation_payment(p_payment_id uuid)
RETURNS public.thix_id_activation_payments
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_payment public.thix_id_activation_payments%ROWTYPE;
BEGIN
 IF auth.uid() IS NULL OR NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
 SELECT * INTO v_payment FROM public.thix_id_activation_payments WHERE id=p_payment_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Activation payment not found'; END IF;
 IF v_payment.status <> 'pending' THEN RAISE EXCEPTION 'This activation payment has already been reviewed'; END IF;
 UPDATE public.thix_id_activation_payments SET status='rejected',reviewed_at=now()
  WHERE id=p_payment_id RETURNING * INTO v_payment;
 INSERT INTO public.notifications(user_id,title,body)
  VALUES(v_payment.user_id,'THIX ID activation payment needs review','Your activation payment was rejected. Please review the payment details or contact support.');
 RETURN v_payment;
END; $$;
REVOKE ALL ON FUNCTION public.admin_reject_thix_id_activation_payment(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_reject_thix_id_activation_payment(uuid) TO authenticated;

-- The issued purchase ID can only be activated after its matching activation payment is approved.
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
 IF v_order.status<>'issued' THEN RAISE EXCEPTION 'This THIX ID has not been issued'; END IF;
 IF NOT EXISTS (SELECT 1 FROM public.thix_id_activation_payments p
   WHERE p.user_id=auth.uid() AND upper(p.thix_id)=upper(v_order.thix_id) AND p.status='approved') THEN
  RAISE EXCEPTION 'Your THIX ID activation payment must be approved first';
 END IF;
 UPDATE public.thix_id_orders SET status='active' WHERE id=v_order.id RETURNING * INTO v_order;
 PERFORM set_config('app.thix_activation_rpc','yes',true);
 UPDATE public.profiles SET thix_id_active=true,account_status='activated' WHERE id=auth.uid();
 INSERT INTO public.notifications(user_id,title,body)
  VALUES(auth.uid(),'THIX ID activated','Your THIX ID is now active. You can choose a withdrawal upgrade plan.');
 RETURN v_order;
END; $$;
REVOKE ALL ON FUNCTION public.verify_thix_id_activation(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.verify_thix_id_activation(text) TO authenticated;

-- Admin-controlled withdrawal upgrade requirement.
CREATE TABLE IF NOT EXISTS public.thix_withdrawal_settings (
 id integer PRIMARY KEY DEFAULT 1 CHECK (id=1),
 require_upgrade boolean NOT NULL DEFAULT true,
 updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO public.thix_withdrawal_settings(id,require_upgrade)
 VALUES(1,true) ON CONFLICT(id) DO NOTHING;
ALTER TABLE public.thix_withdrawal_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "signed in read withdrawal settings" ON public.thix_withdrawal_settings;
CREATE POLICY "signed in read withdrawal settings" ON public.thix_withdrawal_settings
 FOR SELECT TO authenticated USING(true);
DROP POLICY IF EXISTS "admins manage withdrawal settings" ON public.thix_withdrawal_settings;
CREATE POLICY "admins manage withdrawal settings" ON public.thix_withdrawal_settings
 FOR ALL TO authenticated USING(public.is_admin()) WITH CHECK(public.is_admin());
GRANT SELECT,INSERT,UPDATE ON public.thix_withdrawal_settings TO authenticated;

-- If require_upgrade=true, require the active upgrade code and enforce its plan.
-- If false, require only the user's own issued-and-activated base THIX ID.
CREATE OR REPLACE FUNCTION public.guard_withdrawal_upgrade_thix_id()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE
 v_profile public.profiles%ROWTYPE;
 v_require_upgrade boolean := true;
 v_base_id text;
BEGIN
 SELECT * INTO v_profile FROM public.profiles WHERE id=NEW.user_id FOR UPDATE;
 IF NOT FOUND OR v_profile.thix_id_active IS DISTINCT FROM true OR v_profile.account_status <> 'activated' THEN
  RAISE EXCEPTION 'Activate your THIX ID before requesting a withdrawal';
 END IF;
 SELECT require_upgrade INTO v_require_upgrade FROM public.thix_withdrawal_settings WHERE id=1;
 v_require_upgrade := coalesce(v_require_upgrade,true);
 IF v_require_upgrade THEN
  IF v_profile.active_plan_id IS NULL OR coalesce(trim(v_profile.active_plan_thix_id),'')='' THEN
   RAISE EXCEPTION 'An approved withdrawal upgrade plan is required';
  END IF;
  IF v_profile.active_plan_expires_at IS NOT NULL AND v_profile.active_plan_expires_at <= now() THEN
   RAISE EXCEPTION 'Your withdrawal upgrade plan has expired';
  END IF;
  IF upper(trim(coalesce(NEW.thix_id_reference,''))) <> upper(trim(v_profile.active_plan_thix_id)) THEN
   RAISE EXCEPTION 'Enter the exact activated upgrade THIX ID for your account';
  END IF;
  IF v_profile.active_plan_withdrawal_limit IS NOT NULL AND
     coalesce(v_profile.active_plan_withdrawals_used,0) >= v_profile.active_plan_withdrawal_limit THEN
   RAISE EXCEPTION 'Your withdrawal limit for this plan has been reached';
  END IF;
  UPDATE public.profiles SET active_plan_withdrawals_used=coalesce(active_plan_withdrawals_used,0)+1
   WHERE id=NEW.user_id;
 ELSE
  SELECT o.thix_id INTO v_base_id
   FROM public.thix_id_orders o
   WHERE o.user_id=NEW.user_id AND o.status='active'
   ORDER BY o.created_at DESC LIMIT 1;
  IF coalesce(trim(v_base_id),'')='' OR
     upper(trim(coalesce(NEW.thix_id_reference,''))) <> upper(trim(v_base_id)) THEN
   RAISE EXCEPTION 'Enter the exact activated THIX ID issued to your account';
  END IF;
 END IF;
 RETURN NEW;
END; $$;
-- Remove the older unconditional upgrade gate so the admin toggle controls the rule.
DROP TRIGGER IF EXISTS guard_plan_withdrawal_trigger ON public.withdrawal_requests;
DROP TRIGGER IF EXISTS guard_withdrawal_upgrade_thix_id_before_insert ON public.withdrawal_requests;
CREATE TRIGGER guard_withdrawal_upgrade_thix_id_before_insert
 BEFORE INSERT ON public.withdrawal_requests FOR EACH ROW
 EXECUTE FUNCTION public.guard_withdrawal_upgrade_thix_id();
