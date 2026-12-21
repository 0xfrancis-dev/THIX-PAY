-- THIX PAY Account Upgrade benefits (2026-12)
-- Run this migration in Supabase SQL Editor AFTER the existing upgrade/withdrawal migrations.
-- It does not issue a new THIX ID. The purchased, activated THIX ID remains the withdrawal ID.

ALTER TABLE public.thix_upgrade_plans
  ADD COLUMN IF NOT EXISTS daily_withdrawal_limit numeric(14,2),
  ADD COLUMN IF NOT EXISTS benefit_label text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS benefit_detail text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS benefit_key text NOT NULL DEFAULT '';

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS active_plan_daily_withdrawal_limit numeric(14,2),
  ADD COLUMN IF NOT EXISTS active_plan_daily_withdrawn numeric(14,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS active_plan_daily_withdrawal_date date,
  ADD COLUMN IF NOT EXISTS active_plan_benefit_key text,
  ADD COLUMN IF NOT EXISTS active_plan_benefit_label text,
  ADD COLUMN IF NOT EXISTS active_plan_benefit_detail text;

-- Seed/update the five requested plans. Old legacy plans are hidden.
UPDATE public.thix_upgrade_plans SET active=false
WHERE plan_key IN ('basic','standard','premium');

INSERT INTO public.thix_upgrade_plans
  (plan_key,name,price,withdrawal_limit,duration_hours,daily_withdrawal_limit,benefit_label,benefit_detail,benefit_key,active,sort_order)
VALUES
 ('bronze','Bronze',25000,NULL,NULL,20000,'REGULAR','Faster reward review','faster_review',true,1),
 ('silver','Silver',35000,NULL,NULL,250000,'BALANCED','Priority tasks','priority_tasks',true,2),
 ('gold','Gold',50000,NULL,NULL,500000,'ADVANCED','Double video rewards','double_video_rewards',true,3),
 ('platinum','Platinum',75000,NULL,NULL,1000000,'PREMIUM','Dedicated support','dedicated_support',true,4),
 ('diamond','Diamond',100000,NULL,NULL,NULL,'MAXIMUM','Highest referral tier','highest_referral_tier',true,5)
ON CONFLICT(plan_key) DO UPDATE SET
 name=EXCLUDED.name,price=EXCLUDED.price,withdrawal_limit=NULL,duration_hours=NULL,
 daily_withdrawal_limit=EXCLUDED.daily_withdrawal_limit,
 benefit_label=EXCLUDED.benefit_label,benefit_detail=EXCLUDED.benefit_detail,
 benefit_key=EXCLUDED.benefit_key,active=true,sort_order=EXCLUDED.sort_order,updated_at=now();

CREATE OR REPLACE FUNCTION public.admin_approve_thix_upgrade(p_order_id uuid)
RETURNS public.thix_upgrade_orders
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE v_order public.thix_upgrade_orders%ROWTYPE; v_plan public.thix_upgrade_plans%ROWTYPE;
BEGIN
 IF auth.uid() IS NULL OR NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
 SELECT * INTO v_order FROM public.thix_upgrade_orders WHERE id=p_order_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Account Upgrade payment request not found'; END IF;
 IF v_order.status <> 'pending' THEN RAISE EXCEPTION 'This payment request has already been reviewed'; END IF;
 SELECT * INTO v_plan FROM public.thix_upgrade_plans WHERE id=v_order.plan_id AND active=true;
 IF NOT FOUND THEN RAISE EXCEPTION 'This Account Upgrade plan is no longer available'; END IF;
 UPDATE public.thix_upgrade_orders
 SET status='approved',generated_thix_id=NULL,reviewed_at=now()
 WHERE id=p_order_id RETURNING * INTO v_order;
 UPDATE public.profiles SET
   active_plan_id=v_plan.id,active_plan_name=v_plan.name,active_plan_thix_id=NULL,
   active_plan_expires_at=NULL,active_plan_withdrawal_limit=NULL,active_plan_withdrawals_used=0,
   active_plan_daily_withdrawal_limit=v_plan.daily_withdrawal_limit,
   active_plan_daily_withdrawn=0,
   active_plan_daily_withdrawal_date=(now() AT TIME ZONE 'Africa/Lagos')::date,
   active_plan_benefit_key=v_plan.benefit_key,
   active_plan_benefit_label=v_plan.benefit_label,
   active_plan_benefit_detail=v_plan.benefit_detail
 WHERE id=v_order.user_id;
 INSERT INTO public.notifications(user_id,title,body)
 VALUES(v_order.user_id,'Account Upgrade approved',
   'Your '||v_plan.name||' account level is active. '||v_plan.benefit_detail||
   '. Your daily withdrawal limit is '||
   CASE WHEN v_plan.daily_withdrawal_limit IS NULL THEN 'unlimited review' ELSE '₦'||to_char(v_plan.daily_withdrawal_limit,'FM999,999,999,990') END||
   '. Continue using your original activated THIX ID.');
 RETURN v_order;
END; $$;
REVOKE ALL ON FUNCTION public.admin_approve_thix_upgrade(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_approve_thix_upgrade(uuid) TO authenticated;

-- Enforce the daily monetary cap in the database, using Nigeria local calendar dates.
-- Diamond has unlimited review; all plans still require sufficient wallet balance and the original activated THIX ID.
CREATE OR REPLACE FUNCTION public.guard_withdrawal_upgrade_thix_id()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE
 v_profile public.profiles%ROWTYPE;
 v_require_upgrade boolean := true;
 v_original_thix_id text;
 v_today date := (now() AT TIME ZONE 'Africa/Lagos')::date;
BEGIN
 SELECT * INTO v_profile FROM public.profiles WHERE id=NEW.user_id FOR UPDATE;
 IF NOT FOUND OR v_profile.thix_id_active IS DISTINCT FROM true OR v_profile.account_status <> 'activated' THEN
   RAISE EXCEPTION 'Activate your purchased THIX ID before requesting a withdrawal';
 END IF;
 SELECT require_upgrade INTO v_require_upgrade FROM public.thix_withdrawal_settings WHERE id=1;
 v_require_upgrade := COALESCE(v_require_upgrade,true);
 SELECT o.thix_id INTO v_original_thix_id FROM public.thix_id_orders o
 WHERE o.user_id=NEW.user_id AND o.status='active'
 ORDER BY o.created_at DESC LIMIT 1;
 IF COALESCE(trim(v_original_thix_id),'')='' OR
    upper(trim(COALESCE(NEW.thix_id_reference,'')))<>upper(trim(v_original_thix_id)) THEN
   RAISE EXCEPTION 'Enter the original activated THIX ID issued through Buy THIX ID';
 END IF;
 IF v_require_upgrade THEN
   IF v_profile.active_plan_id IS NULL THEN
     RAISE EXCEPTION 'Purchase and receive approval for an Account Upgrade plan before withdrawing';
   END IF;
   IF v_profile.active_plan_expires_at IS NOT NULL AND v_profile.active_plan_expires_at<=now() THEN
     RAISE EXCEPTION 'Your Account Upgrade plan has expired. Please upgrade again.';
   END IF;
   IF v_profile.active_plan_daily_withdrawal_date IS DISTINCT FROM v_today THEN
     UPDATE public.profiles SET active_plan_daily_withdrawn=0,active_plan_daily_withdrawal_date=v_today WHERE id=NEW.user_id;
     v_profile.active_plan_daily_withdrawn:=0;
   END IF;
   IF v_profile.active_plan_daily_withdrawal_limit IS NOT NULL AND
      v_profile.active_plan_daily_withdrawn+NEW.amount>v_profile.active_plan_daily_withdrawal_limit THEN
     RAISE EXCEPTION 'This withdrawal exceeds your remaining daily Account Upgrade limit';
   END IF;
   UPDATE public.profiles SET active_plan_daily_withdrawn=active_plan_daily_withdrawn+NEW.amount
   WHERE id=NEW.user_id;
 END IF;
 RETURN NEW;
END; $$;

DROP TRIGGER IF EXISTS guard_plan_withdrawal_trigger ON public.withdrawal_requests;
DROP TRIGGER IF EXISTS guard_withdrawal_upgrade_thix_id_before_insert ON public.withdrawal_requests;
CREATE TRIGGER guard_withdrawal_upgrade_thix_id_before_insert
BEFORE INSERT ON public.withdrawal_requests
FOR EACH ROW EXECUTE FUNCTION public.guard_withdrawal_upgrade_thix_id();

CREATE OR REPLACE FUNCTION public.refund_plan_withdrawal_quota()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
 IF OLD.status='pending' AND NEW.status='rejected' THEN
   UPDATE public.profiles SET active_plan_daily_withdrawn=greatest(0,active_plan_daily_withdrawn-NEW.amount)
   WHERE id=NEW.user_id
     AND active_plan_daily_withdrawal_date=(now() AT TIME ZONE 'Africa/Lagos')::date;
 END IF;
 RETURN NEW;
END; $$;
DROP TRIGGER IF EXISTS refund_plan_withdrawal_quota_trigger ON public.withdrawal_requests;
CREATE TRIGGER refund_plan_withdrawal_quota_trigger
AFTER UPDATE OF status ON public.withdrawal_requests
FOR EACH ROW EXECUTE FUNCTION public.refund_plan_withdrawal_quota();

COMMENT ON COLUMN public.thix_upgrade_plans.daily_withdrawal_limit IS 'Daily NGN withdrawal review cap; NULL means unlimited review.';
COMMENT ON COLUMN public.profiles.active_plan_daily_withdrawal_limit IS 'Active account plan daily NGN withdrawal cap; NULL means unlimited review.';
