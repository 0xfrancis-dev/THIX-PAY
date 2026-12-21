-- THIX PAY registration field order and profile metadata migration.
-- Run AFTER schema.sql, thix-registration-welcome-bonus.sql, and
-- thix-referral-program-and-admin-settings.sql.
-- This migration keeps the existing welcome-bonus and referral-credit logic.

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS first_name text,
  ADD COLUMN IF NOT EXISTS last_name text,
  ADD COLUMN IF NOT EXISTS country text NOT NULL DEFAULT 'Nigeria',
  ADD COLUMN IF NOT EXISTS account_status text NOT NULL DEFAULT 'Individual';

-- Store first/last name separately while keeping full_name for existing screens.
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_welcome numeric(14,2);
  v_commission numeric(14,2);
  v_award_id uuid;
  v_referrer uuid;
  v_entered_code text;
  v_own_code text;
  v_first text;
  v_last text;
  v_full text;
BEGIN
  v_first := nullif(btrim(NEW.raw_user_meta_data->>'first_name'), '');
  v_last := nullif(btrim(NEW.raw_user_meta_data->>'last_name'), '');
  v_full := coalesce(
    nullif(btrim(NEW.raw_user_meta_data->>'full_name'), ''),
    concat_ws(' ', v_first, v_last),
    ''
  );
  v_entered_code := upper(nullif(btrim(NEW.raw_user_meta_data->>'referral_code'), ''));
  v_own_code := 'THIX' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));

  INSERT INTO public.profiles(
    id, full_name, email, role, phone_number, first_name, last_name,
    country, account_status, referral_code, referred_by_code
  ) VALUES (
    NEW.id, v_full, NEW.email, 'customer',
    nullif(btrim(NEW.raw_user_meta_data->>'phone_number'), ''),
    v_first, v_last,
    coalesce(nullif(btrim(NEW.raw_user_meta_data->>'country'), ''), 'Nigeria'),
    coalesce(nullif(btrim(NEW.raw_user_meta_data->>'account_status'), ''), 'Individual'),
    v_own_code, NULL
  )
  ON CONFLICT (id) DO NOTHING;

  -- Credit the configured welcome bonus once per account.
  SELECT amount INTO v_welcome
  FROM public.thix_welcome_bonus_settings WHERE id = 1;
  v_welcome := coalesce(v_welcome, 1000);

  INSERT INTO public.thix_welcome_bonus_awards(user_id, amount)
  VALUES (NEW.id, v_welcome)
  ON CONFLICT (user_id) DO NOTHING
  RETURNING id INTO v_award_id;

  INSERT INTO public.wallets(user_id, available, pending)
  VALUES (NEW.id, 0, 0)
  ON CONFLICT (user_id) DO NOTHING;

  IF v_award_id IS NOT NULL THEN
    UPDATE public.wallets
    SET available = available + v_welcome, updated_at = now()
    WHERE user_id = NEW.id;

    INSERT INTO public.transactions(user_id, reference, kind, description, amount, status)
    VALUES (
      NEW.id,
      'WELCOME-' || replace(NEW.id::text, '-', ''),
      'welcome_bonus',
      'THIX PAY new account welcome bonus',
      v_welcome,
      'completed'
    ) ON CONFLICT (reference) DO NOTHING;

    INSERT INTO public.notifications(user_id, title, body)
    VALUES (
      NEW.id,
      'Welcome bonus credited',
      'Your welcome bonus of ₦' || to_char(v_welcome, 'FM999,999,990.00') ||
      ' has been added to your available wallet balance.'
    );
  END IF;

  -- Credit the referrer once when the supplied code belongs to another user.
  IF v_entered_code IS NOT NULL THEN
    SELECT id INTO v_referrer
    FROM public.profiles
    WHERE upper(referral_code) = v_entered_code AND id <> NEW.id
    LIMIT 1;

    IF v_referrer IS NOT NULL THEN
      SELECT commission_amount INTO v_commission
      FROM public.thix_referral_settings WHERE id = 1;
      v_commission := coalesce(v_commission, 5500);

      INSERT INTO public.thix_referrals(
        referrer_user_id, referred_user_id, referral_code, commission_amount, status
      ) VALUES (
        v_referrer, NEW.id, v_entered_code, v_commission, 'credited'
      )
      ON CONFLICT (referred_user_id) DO NOTHING
      RETURNING id INTO v_award_id;

      IF v_award_id IS NOT NULL THEN
        UPDATE public.profiles
        SET referred_by_code = v_entered_code
        WHERE id = NEW.id;

        INSERT INTO public.wallets(user_id, available, pending)
        VALUES (v_referrer, v_commission, 0)
        ON CONFLICT (user_id) DO UPDATE SET
          available = public.wallets.available + EXCLUDED.available,
          updated_at = now();

        INSERT INTO public.transactions(user_id, reference, kind, description, amount, status)
        VALUES (
          v_referrer,
          'REFERRAL-' || replace(NEW.id::text, '-', ''),
          'referral_commission',
          'Referral commission for a new THIX PAY member',
          v_commission,
          'completed'
        ) ON CONFLICT (reference) DO NOTHING;

        INSERT INTO public.notifications(user_id, title, body)
        VALUES (
          v_referrer,
          'Referral commission credited',
          'You earned ₦' || to_char(v_commission, 'FM999,999,990.00') ||
          ' for a successful referral.'
        );
      END IF;
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
AFTER INSERT ON auth.users
FOR EACH ROW EXECUTE PROCEDURE public.handle_new_user();
