-- THIX PAY Account Upgrade: plans change the account level only.
-- The original THIX ID issued by Buy THIX ID remains the sole withdrawal ID.

CREATE OR REPLACE FUNCTION public.admin_approve_thix_upgrade(p_order_id uuid)
RETURNS public.thix_upgrade_orders
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order public.thix_upgrade_orders%ROWTYPE;
  v_plan public.thix_upgrade_plans%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Administrator access required';
  END IF;

  SELECT * INTO v_order
  FROM public.thix_upgrade_orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Account Upgrade payment request not found';
  END IF;
  IF v_order.status <> 'pending' THEN
    RAISE EXCEPTION 'This payment request has already been reviewed';
  END IF;

  SELECT * INTO v_plan
  FROM public.thix_upgrade_plans
  WHERE id = v_order.plan_id AND active = true;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This Account Upgrade plan is no longer available';
  END IF;

  -- No generated THIX ID: only update the user's account level/benefits.
  UPDATE public.thix_upgrade_orders
  SET status = 'approved', generated_thix_id = NULL, reviewed_at = now()
  WHERE id = p_order_id
  RETURNING * INTO v_order;

  UPDATE public.profiles
  SET active_plan_id = v_plan.id,
      active_plan_name = v_plan.name,
      active_plan_thix_id = NULL,
      active_plan_expires_at = CASE
        WHEN v_plan.duration_hours IS NULL THEN NULL
        ELSE now() + make_interval(hours => v_plan.duration_hours)
      END,
      active_plan_withdrawal_limit = v_plan.withdrawal_limit,
      active_plan_withdrawals_used = 0
  WHERE id = v_order.user_id;

  INSERT INTO public.notifications(user_id, title, body)
  VALUES (
    v_order.user_id,
    'Account Upgrade approved',
    'Your ' || v_plan.name || ' account level is now active. Continue using your original THIX ID for withdrawals.'
  );

  RETURN v_order;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_approve_thix_upgrade(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_approve_thix_upgrade(uuid) TO authenticated;

-- Replace earlier upgrade-ID validation with original purchased THIX ID validation.
CREATE OR REPLACE FUNCTION public.guard_withdrawal_upgrade_thix_id()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_profile public.profiles%ROWTYPE;
  v_require_upgrade boolean := true;
  v_original_thix_id text;
BEGIN
  SELECT * INTO v_profile
  FROM public.profiles
  WHERE id = NEW.user_id
  FOR UPDATE;

  IF NOT FOUND
     OR v_profile.thix_id_active IS DISTINCT FROM true
     OR v_profile.account_status <> 'activated' THEN
    RAISE EXCEPTION 'Activate your purchased THIX ID before requesting a withdrawal';
  END IF;

  SELECT require_upgrade INTO v_require_upgrade
  FROM public.thix_withdrawal_settings
  WHERE id = 1;
  v_require_upgrade := COALESCE(v_require_upgrade, true);

  IF v_require_upgrade THEN
    IF v_profile.active_plan_id IS NULL THEN
      RAISE EXCEPTION 'Purchase and receive approval for an Account Upgrade plan before withdrawing';
    END IF;
    IF v_profile.active_plan_expires_at IS NOT NULL
       AND v_profile.active_plan_expires_at <= now() THEN
      RAISE EXCEPTION 'Your Account Upgrade plan has expired. Please upgrade again.';
    END IF;
    IF v_profile.active_plan_withdrawal_limit IS NOT NULL
       AND COALESCE(v_profile.active_plan_withdrawals_used, 0) >= v_profile.active_plan_withdrawal_limit THEN
      RAISE EXCEPTION 'You have used all withdrawals included in your Account Upgrade level';
    END IF;
  END IF;

  SELECT o.thix_id INTO v_original_thix_id
  FROM public.thix_id_orders o
  WHERE o.user_id = NEW.user_id
    AND o.status = 'active'
  ORDER BY o.created_at DESC
  LIMIT 1;

  IF COALESCE(trim(v_original_thix_id), '') = ''
     OR upper(trim(COALESCE(NEW.thix_id_reference, ''))) <> upper(trim(v_original_thix_id)) THEN
    RAISE EXCEPTION 'Enter the original activated THIX ID issued through Buy THIX ID';
  END IF;

  IF v_require_upgrade THEN
    UPDATE public.profiles
    SET active_plan_withdrawals_used = COALESCE(active_plan_withdrawals_used, 0) + 1
    WHERE id = NEW.user_id;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS guard_plan_withdrawal_trigger ON public.withdrawal_requests;
DROP TRIGGER IF EXISTS guard_withdrawal_upgrade_thix_id_before_insert ON public.withdrawal_requests;

CREATE TRIGGER guard_withdrawal_upgrade_thix_id_before_insert
BEFORE INSERT ON public.withdrawal_requests
FOR EACH ROW
EXECUTE FUNCTION public.guard_withdrawal_upgrade_thix_id();
