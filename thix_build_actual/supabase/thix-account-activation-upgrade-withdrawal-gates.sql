-- THIX PAY staged access rules
-- Stage 1: THIX ID payment is approved and the customer verifies the issued ID.
-- Stage 2: account activation unlocks claims, tasks and upgrade-plan purchases.
-- Stage 3: an approved upgrade plan unlocks withdrawals within its limits.

-- Upgrade approval must NOT activate the account. Account activation is handled
-- only by verify_thix_id_activation() in thix-id-proof-activation-claims.sql.
CREATE OR REPLACE FUNCTION public.admin_approve_thix_upgrade(p_order_id uuid)
RETURNS public.thix_upgrade_orders
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE
  v_order public.thix_upgrade_orders%ROWTYPE;
  v_plan public.thix_upgrade_plans%ROWTYPE;
  v_code text;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Administrator access required';
  END IF;

  SELECT * INTO v_order FROM public.thix_upgrade_orders
  WHERE id=p_order_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Upgrade payment request not found'; END IF;
  IF v_order.status <> 'pending' THEN RAISE EXCEPTION 'This payment request has already been reviewed'; END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id=v_order.user_id AND thix_id_active=true AND account_status='activated'
  ) THEN
    RAISE EXCEPTION 'Customer must activate their THIX ID before an upgrade can be approved';
  END IF;

  SELECT * INTO v_plan FROM public.thix_upgrade_plans WHERE id=v_order.plan_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Upgrade plan no longer exists'; END IF;

  v_code := 'THIX-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,12));
  UPDATE public.thix_upgrade_orders
  SET status='approved', generated_thix_id=v_code, reviewed_at=now()
  WHERE id=p_order_id RETURNING * INTO v_order;

  UPDATE public.profiles
  SET active_plan_id=v_plan.id,
      active_plan_name=v_plan.name,
      active_plan_thix_id=v_code,
      active_plan_expires_at=CASE WHEN v_plan.duration_hours IS NULL THEN NULL ELSE now()+make_interval(hours=>v_plan.duration_hours) END,
      active_plan_withdrawal_limit=v_plan.withdrawal_limit,
      active_plan_withdrawals_used=0
  WHERE id=v_order.user_id;

  INSERT INTO public.notifications(user_id,title,body)
  VALUES(v_order.user_id,'Upgrade approved',
    'Your '||v_plan.name||' payment was approved. Your withdrawal THIX ID reference is '||v_code||'.');
  RETURN v_order;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_approve_thix_upgrade(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_approve_thix_upgrade(uuid) TO authenticated;

-- Withdrawal insert is only allowed when BOTH account activation and a valid
-- upgrade plan exist. The existing quota counter remains enforced atomically.
CREATE OR REPLACE FUNCTION public.guard_plan_withdrawal()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE p public.profiles%ROWTYPE;
BEGIN
  SELECT * INTO p FROM public.profiles WHERE id=NEW.user_id FOR UPDATE;
  IF NOT FOUND OR p.thix_id_active IS DISTINCT FROM true OR p.account_status <> 'activated' THEN
    RAISE EXCEPTION 'Activate your THIX ID before requesting a withdrawal';
  END IF;
  IF p.active_plan_id IS NULL OR p.active_plan_thix_id IS NULL THEN
    RAISE EXCEPTION 'Purchase and activate an upgrade plan before withdrawing';
  END IF;
  IF p.active_plan_expires_at IS NOT NULL AND p.active_plan_expires_at <= now() THEN
    RAISE EXCEPTION 'Your upgrade plan has expired. Please upgrade again.';
  END IF;
  IF upper(trim(coalesce(NEW.thix_id_reference,''))) <> upper(p.active_plan_thix_id) THEN
    RAISE EXCEPTION 'Enter your current withdrawal THIX ID reference';
  END IF;
  IF p.active_plan_withdrawal_limit IS NOT NULL
     AND p.active_plan_withdrawals_used >= p.active_plan_withdrawal_limit THEN
    RAISE EXCEPTION 'You have used all withdrawals included in this plan';
  END IF;
  UPDATE public.profiles
  SET active_plan_withdrawals_used=active_plan_withdrawals_used+1
  WHERE id=NEW.user_id;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS guard_plan_withdrawal_trigger ON public.withdrawal_requests;
CREATE TRIGGER guard_plan_withdrawal_trigger
BEFORE INSERT ON public.withdrawal_requests
FOR EACH ROW EXECUTE FUNCTION public.guard_plan_withdrawal();

-- Enforce account activation for direct task submissions too (not just UI).
DROP POLICY IF EXISTS "submission owner insert" ON public.task_submissions;
CREATE POLICY "submission owner insert" ON public.task_submissions
FOR INSERT TO authenticated
WITH CHECK (
  user_id=(select auth.uid())
  AND EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id=(select auth.uid())
      AND p.thix_id_active=true
      AND p.account_status='activated'
  )
);

-- Keep claims activation-gated by the existing claim_thix_reward() RPC.
-- Upgrade order submission also requires account activation.
DROP POLICY IF EXISTS "customers submit own upgrade orders" ON public.thix_upgrade_orders;
CREATE POLICY "customers submit own upgrade orders" ON public.thix_upgrade_orders
FOR INSERT TO authenticated
WITH CHECK (
  user_id=(select auth.uid())
  AND status='pending'
  AND generated_thix_id IS NULL
  AND (storage.foldername(proof_path))[1]=(select auth.uid())::text
  AND EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id=(select auth.uid()) AND p.thix_id_active=true AND p.account_status='activated'
  )
  AND EXISTS (
    SELECT 1 FROM public.thix_upgrade_plans plan
    WHERE plan.id=thix_upgrade_orders.plan_id
      AND plan.active=true
      AND plan.price=thix_upgrade_orders.price
      AND plan.name=thix_upgrade_orders.plan_name
  )
);

COMMENT ON FUNCTION public.admin_approve_thix_upgrade(uuid) IS
'Approves upgrade payment only for an already activated account; never activates the base account.';
