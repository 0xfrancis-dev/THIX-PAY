-- THIX PAY upgrade plans, manual payment review and plan-gated withdrawals
-- Run after schema.sql and the existing THIX ID/payment migrations.

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS active_plan_id uuid,
  ADD COLUMN IF NOT EXISTS active_plan_name text,
  ADD COLUMN IF NOT EXISTS active_plan_thix_id text,
  ADD COLUMN IF NOT EXISTS active_plan_expires_at timestamptz,
  ADD COLUMN IF NOT EXISTS active_plan_withdrawal_limit integer,
  ADD COLUMN IF NOT EXISTS active_plan_withdrawals_used integer NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS public.thix_upgrade_plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  plan_key text NOT NULL UNIQUE,
  name text NOT NULL,
  price numeric(12,2) NOT NULL CHECK(price >= 0),
  withdrawal_limit integer CHECK(withdrawal_limit IS NULL OR withdrawal_limit > 0),
  duration_hours integer CHECK(duration_hours IS NULL OR duration_hours > 0),
  active boolean NOT NULL DEFAULT true,
  sort_order integer NOT NULL DEFAULT 0,
  updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO public.thix_upgrade_plans(plan_key,name,price,withdrawal_limit,duration_hours,sort_order) VALUES
 ('basic','Basic Key',6200,1,24,1),
 ('standard','Standard Key',9400,2,48,2),
 ('premium','Premium Key',14900,3,72,3),
 ('gold','Gold Key',25600,4,96,4),
 ('platinum','Platinum Key',35900,5,120,5),
 ('diamond','Diamond Key',42800,NULL,NULL,6)
ON CONFLICT(plan_key) DO NOTHING;
ALTER TABLE public.thix_upgrade_plans ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "anyone signed in can view active upgrade plans" ON public.thix_upgrade_plans;
CREATE POLICY "anyone signed in can view active upgrade plans" ON public.thix_upgrade_plans FOR SELECT TO authenticated USING(active OR public.is_admin());
DROP POLICY IF EXISTS "admins manage upgrade plans" ON public.thix_upgrade_plans;
CREATE POLICY "admins manage upgrade plans" ON public.thix_upgrade_plans FOR ALL TO authenticated USING(public.is_admin()) WITH CHECK(public.is_admin());
GRANT SELECT,INSERT,UPDATE,DELETE ON public.thix_upgrade_plans TO authenticated;

CREATE TABLE IF NOT EXISTS public.thix_upgrade_orders (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
 plan_id uuid NOT NULL REFERENCES public.thix_upgrade_plans(id),
 plan_name text NOT NULL,
 price numeric(12,2) NOT NULL CHECK(price >= 0),
 payment_reference text NOT NULL CHECK(length(trim(payment_reference)) BETWEEN 4 AND 120),
 proof_path text NOT NULL,
 status text NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','approved','rejected')),
 generated_thix_id text UNIQUE,
 reviewed_at timestamptz,
 created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS profiles_active_plan_thix_id_uidx ON public.profiles(active_plan_thix_id) WHERE active_plan_thix_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS thix_upgrade_orders_status_idx ON public.thix_upgrade_orders(status,created_at DESC);
CREATE INDEX IF NOT EXISTS thix_upgrade_orders_user_idx ON public.thix_upgrade_orders(user_id,created_at DESC);
ALTER TABLE public.thix_upgrade_orders ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "customers read own upgrade orders and admins read all" ON public.thix_upgrade_orders;
CREATE POLICY "customers read own upgrade orders and admins read all" ON public.thix_upgrade_orders FOR SELECT TO authenticated USING(user_id=auth.uid() OR public.is_admin());
DROP POLICY IF EXISTS "customers submit own upgrade orders" ON public.thix_upgrade_orders;
CREATE POLICY "customers submit own upgrade orders" ON public.thix_upgrade_orders FOR INSERT TO authenticated WITH CHECK(user_id=auth.uid() AND status='pending' AND generated_thix_id IS NULL AND (storage.foldername(proof_path))[1]=auth.uid()::text AND EXISTS(SELECT 1 FROM public.thix_upgrade_plans p WHERE p.id=thix_upgrade_orders.plan_id AND p.active AND p.price=thix_upgrade_orders.price AND p.name=thix_upgrade_orders.plan_name));
GRANT SELECT,INSERT ON public.thix_upgrade_orders TO authenticated;

-- Reuse the existing private receipt bucket, with user-owned folders.
INSERT INTO storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
VALUES('thix-payment-proofs','thix-payment-proofs',false,5242880,ARRAY['image/jpeg','image/png','image/webp','application/pdf'])
ON CONFLICT(id) DO NOTHING;
DROP POLICY IF EXISTS "users upload upgrade payment proof" ON storage.objects;
CREATE POLICY "users upload upgrade payment proof" ON storage.objects FOR INSERT TO authenticated
WITH CHECK(bucket_id='thix-payment-proofs' AND (storage.foldername(name))[1]=auth.uid()::text);

CREATE OR REPLACE FUNCTION public.admin_approve_thix_upgrade(p_order_id uuid)
RETURNS public.thix_upgrade_orders
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_order public.thix_upgrade_orders%ROWTYPE; v_plan public.thix_upgrade_plans%ROWTYPE; v_code text;
BEGIN
 IF auth.uid() IS NULL OR NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
 SELECT * INTO v_order FROM public.thix_upgrade_orders WHERE id=p_order_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Upgrade payment request not found'; END IF;
 IF v_order.status <> 'pending' THEN RAISE EXCEPTION 'This payment request has already been reviewed'; END IF;
 SELECT * INTO v_plan FROM public.thix_upgrade_plans WHERE id=v_order.plan_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'Upgrade plan no longer exists'; END IF;
 v_code := 'THIX-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,12));
 UPDATE public.thix_upgrade_orders SET status='approved',generated_thix_id=v_code,reviewed_at=now() WHERE id=p_order_id RETURNING * INTO v_order;
 UPDATE public.profiles SET active_plan_id=v_plan.id,active_plan_name=v_plan.name,active_plan_thix_id=v_code,
   active_plan_expires_at=CASE WHEN v_plan.duration_hours IS NULL THEN NULL ELSE now()+make_interval(hours=>v_plan.duration_hours) END,
   active_plan_withdrawal_limit=v_plan.withdrawal_limit,active_plan_withdrawals_used=0,
   thix_id_active=true,account_status='activated'
 WHERE id=v_order.user_id;
 INSERT INTO public.notifications(user_id,title,body) VALUES(v_order.user_id,'Upgrade approved',
   'Your '||v_plan.name||' payment was approved. Your THIX ID reference is '||v_code||'.');
 RETURN v_order;
END; $$;
REVOKE ALL ON FUNCTION public.admin_approve_thix_upgrade(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_approve_thix_upgrade(uuid) TO authenticated;

ALTER TABLE public.withdrawal_requests ADD COLUMN IF NOT EXISTS thix_id_reference text;
CREATE OR REPLACE FUNCTION public.guard_plan_withdrawal()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE p public.profiles%ROWTYPE;
BEGIN
 SELECT * INTO p FROM public.profiles WHERE id=NEW.user_id FOR UPDATE;
 IF NOT FOUND OR p.active_plan_id IS NULL OR p.active_plan_thix_id IS NULL THEN RAISE EXCEPTION 'Upgrade your account before withdrawing'; END IF;
 IF p.active_plan_expires_at IS NOT NULL AND p.active_plan_expires_at <= now() THEN RAISE EXCEPTION 'Your upgrade plan has expired. Please upgrade again.'; END IF;
 IF upper(trim(coalesce(NEW.thix_id_reference,''))) <> upper(p.active_plan_thix_id) THEN RAISE EXCEPTION 'Enter your current THIX ID reference'; END IF;
 IF p.active_plan_withdrawal_limit IS NOT NULL AND p.active_plan_withdrawals_used >= p.active_plan_withdrawal_limit THEN RAISE EXCEPTION 'You have used all withdrawals included in this plan'; END IF;
 UPDATE public.profiles SET active_plan_withdrawals_used=active_plan_withdrawals_used+1 WHERE id=NEW.user_id;
 RETURN NEW;
END; $$;
DROP TRIGGER IF EXISTS guard_plan_withdrawal_trigger ON public.withdrawal_requests;
CREATE TRIGGER guard_plan_withdrawal_trigger BEFORE INSERT ON public.withdrawal_requests FOR EACH ROW EXECUTE FUNCTION public.guard_plan_withdrawal();

CREATE OR REPLACE FUNCTION public.refund_plan_withdrawal_quota()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
 IF OLD.status='pending' AND NEW.status='rejected' THEN
   UPDATE public.profiles SET active_plan_withdrawals_used=greatest(0,active_plan_withdrawals_used-1) WHERE id=NEW.user_id;
 END IF;
 RETURN NEW;
END; $$;
DROP TRIGGER IF EXISTS refund_plan_withdrawal_quota_trigger ON public.withdrawal_requests;
CREATE TRIGGER refund_plan_withdrawal_quota_trigger AFTER UPDATE OF status ON public.withdrawal_requests FOR EACH ROW EXECUTE FUNCTION public.refund_plan_withdrawal_quota();

-- Add THIX ID reference to the existing atomic withdrawal RPC.
CREATE OR REPLACE FUNCTION public.submit_withdrawal(
 p_amount numeric,p_bank_name text,p_account_name text,p_account_number text,p_thix_id_reference text DEFAULT NULL
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_id uuid; v_wallet public.wallets%ROWTYPE; v_reference text;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;
 IF p_amount IS NULL OR p_amount<1000 THEN RAISE EXCEPTION 'Minimum withdrawal is ₦1,000'; END IF;
 IF length(trim(coalesce(p_bank_name,'')))=0 OR length(trim(coalesce(p_account_name,'')))=0 OR p_account_number !~ '^[0-9]{10}$' THEN RAISE EXCEPTION 'Valid bank details are required'; END IF;
 SELECT * INTO v_wallet FROM public.wallets WHERE user_id=auth.uid() FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Wallet not found'; END IF;
 IF v_wallet.available<p_amount THEN RAISE EXCEPTION 'Insufficient available balance'; END IF;
 UPDATE public.wallets SET available=available-p_amount,pending=pending+p_amount,updated_at=now() WHERE user_id=auth.uid();
 INSERT INTO public.withdrawal_requests(user_id,amount,bank_name,account_name,account_number_last4,thix_id_reference)
 VALUES(auth.uid(),p_amount,trim(p_bank_name),trim(p_account_name),right(p_account_number,4),trim(coalesce(p_thix_id_reference,''))) RETURNING id INTO v_id;
 v_reference := 'WD-'||upper(substr(replace(v_id::text,'-',''),1,12));
 INSERT INTO public.transactions(user_id,reference,kind,description,amount,status) VALUES(auth.uid(),v_reference,'withdrawal','Withdrawal request awaiting manual review',-p_amount,'pending');
 INSERT INTO public.notifications(user_id,title,body) VALUES(auth.uid(),'Withdrawal submitted','Your withdrawal request is pending administrator review.');
 RETURN v_id;
END; $$;
REVOKE ALL ON FUNCTION public.submit_withdrawal(numeric,text,text,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.submit_withdrawal(numeric,text,text,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.submit_withdrawal(numeric,text,text,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_reject_thix_upgrade(p_order_id uuid)
RETURNS public.thix_upgrade_orders
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_order public.thix_upgrade_orders%ROWTYPE;
BEGIN
 IF auth.uid() IS NULL OR NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
 SELECT * INTO v_order FROM public.thix_upgrade_orders WHERE id=p_order_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Upgrade payment request not found'; END IF;
 IF v_order.status <> 'pending' THEN RAISE EXCEPTION 'This payment request has already been reviewed'; END IF;
 UPDATE public.thix_upgrade_orders SET status='rejected',reviewed_at=now() WHERE id=p_order_id RETURNING * INTO v_order;
 INSERT INTO public.notifications(user_id,title,body) VALUES(v_order.user_id,'Upgrade payment needs attention','Your upgrade payment could not be approved. Please check your receipt or contact support.');
 RETURN v_order;
END; $$;
REVOKE ALL ON FUNCTION public.admin_reject_thix_upgrade(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_reject_thix_upgrade(uuid) TO authenticated;
