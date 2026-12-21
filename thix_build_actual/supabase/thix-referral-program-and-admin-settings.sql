-- THIX PAY referral programme: personal codes, one-time referral commission,
-- admin-editable commission amount, and signup attribution.
-- Run after schema.sql and thix-registration-welcome-bonus.sql.

-- The earlier registration migration used profiles.referral_code to store the
-- code entered by the new user. Preserve that value as referred_by_code.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='profiles' AND column_name='referral_code'
  ) AND NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='profiles' AND column_name='referred_by_code'
  ) THEN
    ALTER TABLE public.profiles RENAME COLUMN referral_code TO referred_by_code;
  END IF;
END $$;

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS referral_code text,
  ADD COLUMN IF NOT EXISTS referred_by_code text;

-- Assign a unique personal code to existing accounts that do not have one.
UPDATE public.profiles
SET referral_code = 'THIX' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,8))
WHERE referral_code IS NULL OR btrim(referral_code)='';
CREATE UNIQUE INDEX IF NOT EXISTS profiles_referral_code_unique
  ON public.profiles (upper(referral_code));

CREATE TABLE IF NOT EXISTS public.thix_referral_settings (
  id integer PRIMARY KEY DEFAULT 1 CHECK (id=1),
  commission_amount numeric(14,2) NOT NULL DEFAULT 5500 CHECK (commission_amount>=0),
  updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO public.thix_referral_settings(id,commission_amount)
VALUES (1,5500) ON CONFLICT(id) DO NOTHING;
ALTER TABLE public.thix_referral_settings ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "authenticated read referral settings" ON public.thix_referral_settings;
CREATE POLICY "authenticated read referral settings" ON public.thix_referral_settings
  FOR SELECT TO authenticated USING (true);
DROP POLICY IF EXISTS "admins manage referral settings" ON public.thix_referral_settings;
CREATE POLICY "admins manage referral settings" ON public.thix_referral_settings
  FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
GRANT SELECT, INSERT, UPDATE ON public.thix_referral_settings TO authenticated;

CREATE TABLE IF NOT EXISTS public.thix_referrals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  referrer_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  referred_user_id uuid NOT NULL UNIQUE REFERENCES public.profiles(id) ON DELETE CASCADE,
  referral_code text NOT NULL,
  commission_amount numeric(14,2) NOT NULL CHECK (commission_amount>=0),
  status text NOT NULL DEFAULT 'credited' CHECK (status IN ('credited','pending','rejected')),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (referrer_user_id <> referred_user_id)
);
CREATE INDEX IF NOT EXISTS thix_referrals_referrer_created_idx
  ON public.thix_referrals(referrer_user_id,created_at DESC);
ALTER TABLE public.thix_referrals ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "users read own referrals" ON public.thix_referrals;
CREATE POLICY "users read own referrals" ON public.thix_referrals
  FOR SELECT TO authenticated
  USING (referrer_user_id=auth.uid() OR referred_user_id=auth.uid() OR public.is_admin());
GRANT SELECT ON public.thix_referrals TO authenticated;

-- Replace signup trigger: create each user's own code, record valid attribution,
-- credit the referrer exactly once, and still credit the configured welcome bonus.
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=public
AS $$
DECLARE
  v_welcome numeric(14,2);
  v_commission numeric(14,2);
  v_award_id uuid;
  v_referrer uuid;
  v_entered_code text;
  v_own_code text;
BEGIN
  v_entered_code := upper(nullif(btrim(NEW.raw_user_meta_data->>'referral_code'),''));
  v_own_code := 'THIX' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));

  INSERT INTO public.profiles(id,full_name,email,role,phone_number,referral_code,referred_by_code)
  VALUES (
    NEW.id,
    coalesce(NEW.raw_user_meta_data->>'full_name',''),
    NEW.email,
    'customer',
    nullif(btrim(NEW.raw_user_meta_data->>'phone_number'),''),
    v_own_code,
    NULL
  )
  ON CONFLICT(id) DO NOTHING;

  -- Welcome bonus: exactly once per new account.
  SELECT amount INTO v_welcome FROM public.thix_welcome_bonus_settings WHERE id=1;
  v_welcome := coalesce(v_welcome,1000);
  INSERT INTO public.thix_welcome_bonus_awards(user_id,amount)
  VALUES(NEW.id,v_welcome) ON CONFLICT(user_id) DO NOTHING
  RETURNING id INTO v_award_id;

  INSERT INTO public.wallets(user_id,available,pending)
  VALUES(NEW.id,0,0) ON CONFLICT(user_id) DO NOTHING;

  IF v_award_id IS NOT NULL THEN
    UPDATE public.wallets SET available=available+v_welcome,updated_at=now()
    WHERE user_id=NEW.id;
    INSERT INTO public.transactions(user_id,reference,kind,description,amount,status)
    VALUES(NEW.id,'WELCOME-'||replace(NEW.id::text,'-',''),'welcome_bonus',
      'THIX PAY new account welcome bonus',v_welcome,'completed')
    ON CONFLICT(reference) DO NOTHING;
    INSERT INTO public.notifications(user_id,title,body)
    VALUES(NEW.id,'Welcome bonus credited',
      'Your welcome bonus of ₦'||to_char(v_welcome,'FM999,999,990.00')||
      ' has been added to your available wallet balance.');
  END IF;

  -- A valid, non-self referral receives the configured commission once.
  IF v_entered_code IS NOT NULL THEN
    SELECT id INTO v_referrer FROM public.profiles
    WHERE upper(referral_code)=v_entered_code AND id<>NEW.id
    LIMIT 1;
    IF v_referrer IS NOT NULL THEN
      SELECT commission_amount INTO v_commission
      FROM public.thix_referral_settings WHERE id=1;
      v_commission := coalesce(v_commission,5500);
      INSERT INTO public.thix_referrals(
        referrer_user_id,referred_user_id,referral_code,commission_amount,status
      ) VALUES(v_referrer,NEW.id,v_entered_code,v_commission,'credited')
      ON CONFLICT(referred_user_id) DO NOTHING
      RETURNING id INTO v_award_id;

      IF v_award_id IS NOT NULL THEN
        UPDATE public.profiles SET referred_by_code=v_entered_code WHERE id=NEW.id;
        INSERT INTO public.wallets(user_id,available,pending)
        VALUES(v_referrer,v_commission,0)
        ON CONFLICT(user_id) DO UPDATE SET
          available=public.wallets.available+EXCLUDED.available,updated_at=now();
        INSERT INTO public.transactions(user_id,reference,kind,description,amount,status)
        VALUES(v_referrer,'REFERRAL-'||replace(NEW.id::text,'-',''),
          'referral_commission','Referral commission for a new THIX PAY member',
          v_commission,'completed') ON CONFLICT(reference) DO NOTHING;
        INSERT INTO public.notifications(user_id,title,body)
        VALUES(v_referrer,'Referral commission credited',
          'You earned ₦'||to_char(v_commission,'FM999,999,990.00')||
          ' for a successful referral.');
      END IF;
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created AFTER INSERT ON auth.users
FOR EACH ROW EXECUTE PROCEDURE public.handle_new_user();
