-- THIX PAY registration details and real welcome-bonus credit.
-- Run once in Supabase SQL Editor after schema.sql and the THIX ID upgrade.

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS phone_number text,
  ADD COLUMN IF NOT EXISTS referral_code text;

CREATE TABLE IF NOT EXISTS public.thix_welcome_bonus_settings (
  id integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  amount numeric(14,2) NOT NULL DEFAULT 1000 CHECK (amount >= 0),
  updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO public.thix_welcome_bonus_settings(id, amount)
VALUES (1, 1000) ON CONFLICT (id) DO NOTHING;
ALTER TABLE public.thix_welcome_bonus_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "signed in users read welcome bonus settings" ON public.thix_welcome_bonus_settings;
CREATE POLICY "signed in users read welcome bonus settings"
  ON public.thix_welcome_bonus_settings FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS "admins manage welcome bonus settings" ON public.thix_welcome_bonus_settings;
CREATE POLICY "admins manage welcome bonus settings"
  ON public.thix_welcome_bonus_settings FOR ALL TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());
GRANT SELECT, INSERT, UPDATE ON public.thix_welcome_bonus_settings TO authenticated;

-- One award row per account prevents duplicate welcome credits.
CREATE TABLE IF NOT EXISTS public.thix_welcome_bonus_awards (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL UNIQUE REFERENCES public.profiles(id) ON DELETE CASCADE,
  amount numeric(14,2) NOT NULL CHECK (amount >= 0),
  awarded_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.thix_welcome_bonus_awards ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "users read own welcome bonus award" ON public.thix_welcome_bonus_awards;
CREATE POLICY "users read own welcome bonus award" ON public.thix_welcome_bonus_awards
  FOR SELECT TO authenticated USING (user_id = auth.uid() OR public.is_admin());
GRANT SELECT ON public.thix_welcome_bonus_awards TO authenticated;

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_bonus numeric(14,2);
  v_award_id uuid;
BEGIN
  INSERT INTO public.profiles(id, full_name, email, role, phone_number, referral_code)
  VALUES (
    NEW.id,
    coalesce(NEW.raw_user_meta_data->>'full_name', ''),
    NEW.email,
    'customer',
    nullif(trim(NEW.raw_user_meta_data->>'phone_number'), ''),
    nullif(trim(NEW.raw_user_meta_data->>'referral_code'), '')
  )
  ON CONFLICT (id) DO NOTHING;

  SELECT amount INTO v_bonus
  FROM public.thix_welcome_bonus_settings WHERE id = 1;
  v_bonus := coalesce(v_bonus, 1000);

  INSERT INTO public.thix_welcome_bonus_awards(user_id, amount)
  VALUES (NEW.id, v_bonus)
  ON CONFLICT (user_id) DO NOTHING
  RETURNING id INTO v_award_id;

  IF v_award_id IS NOT NULL THEN
    INSERT INTO public.wallets(user_id, available, pending)
    VALUES (NEW.id, v_bonus, 0)
    ON CONFLICT (user_id) DO UPDATE
      SET available = public.wallets.available + EXCLUDED.available,
          updated_at = now();

    INSERT INTO public.transactions(user_id, reference, kind, description, amount, status)
    VALUES (
      NEW.id,
      'WELCOME-' || replace(NEW.id::text, '-', ''),
      'welcome_bonus',
      'THIX PAY new account welcome bonus',
      v_bonus,
      'completed'
    ) ON CONFLICT (reference) DO NOTHING;

    INSERT INTO public.notifications(user_id, title, body)
    VALUES (
      NEW.id,
      'Welcome bonus credited',
      'Your welcome bonus of ₦' || to_char(v_bonus, 'FM999,999,990.00') || ' has been added to your available wallet balance.'
    );
  ELSE
    INSERT INTO public.wallets(user_id, available, pending)
    VALUES (NEW.id, 0, 0) ON CONFLICT (user_id) DO NOTHING;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE PROCEDURE public.handle_new_user();

-- Correct old SQL bundles as well: use gen_random_uuid() for THIX ID generation.
CREATE OR REPLACE FUNCTION public.admin_issue_thix_id(p_order_id uuid)
RETURNS public.thix_id_orders
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_order public.thix_id_orders%ROWTYPE;
  v_code text;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_admin() THEN
    RAISE EXCEPTION 'Administrator access required';
  END IF;
  SELECT * INTO v_order FROM public.thix_id_orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'THIX ID order not found'; END IF;
  IF v_order.status <> 'pending' THEN RAISE EXCEPTION 'This order has already been reviewed'; END IF;
  IF v_order.proof_path IS NULL THEN RAISE EXCEPTION 'Payment receipt is missing'; END IF;
  v_code := 'THIX-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12));
  UPDATE public.thix_id_orders
    SET status = 'issued', thix_id = v_code, reviewed_at = now()
    WHERE id = p_order_id RETURNING * INTO v_order;
  INSERT INTO public.notifications(user_id, title, body)
    VALUES (v_order.user_id, 'Your THIX ID is ready',
      'Your payment was approved. Your THIX ID is ' || v_code || '. Open Buy THIX ID and paste it into the activation field.');
  INSERT INTO public.audit_logs(actor_id, action, target_type, target_id, details)
    VALUES (auth.uid(), 'thix_id_issued', 'thix_id_order', p_order_id::text,
      jsonb_build_object('user_id', v_order.user_id));
  RETURN v_order;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_issue_thix_id(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_issue_thix_id(uuid) TO authenticated;
