-- THIX PAY: Separate Buy THIX ID payment from Upgrade Plan payment.
-- Run this migration in Supabase SQL Editor before deploying the updated website.

-- Keep the existing payment settings table dedicated to Buy THIX ID.
ALTER TABLE public.thix_payment_settings
  ADD COLUMN IF NOT EXISTS amount numeric(12,2) NOT NULL DEFAULT 6500
  CHECK (amount >= 0);

INSERT INTO public.thix_payment_settings (id, bank_name, account_name, account_number, amount)
VALUES (1, '', '', '', 6500)
ON CONFLICT (id) DO NOTHING;

-- A completely separate account for Upgrade Plan payments.
CREATE TABLE IF NOT EXISTS public.thix_upgrade_payment_settings (
  id integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  bank_name text NOT NULL DEFAULT '',
  account_name text NOT NULL DEFAULT '',
  account_number text NOT NULL DEFAULT '',
  updated_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.thix_upgrade_payment_settings (id, bank_name, account_name, account_number)
VALUES (1, '', '', '')
ON CONFLICT (id) DO NOTHING;

ALTER TABLE public.thix_upgrade_payment_settings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "signed in users read upgrade payment details"
  ON public.thix_upgrade_payment_settings;
CREATE POLICY "signed in users read upgrade payment details"
  ON public.thix_upgrade_payment_settings
  FOR SELECT TO authenticated
  USING (true);

DROP POLICY IF EXISTS "admins manage upgrade payment details"
  ON public.thix_upgrade_payment_settings;
CREATE POLICY "admins manage upgrade payment details"
  ON public.thix_upgrade_payment_settings
  FOR ALL TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());

GRANT SELECT, INSERT, UPDATE ON public.thix_upgrade_payment_settings TO authenticated;
GRANT SELECT, INSERT, UPDATE ON public.thix_payment_settings TO authenticated;

-- Keep the THIX ID purchase amount stored with its own payment settings.
COMMENT ON TABLE public.thix_payment_settings IS
  'Dedicated bank details and purchase amount for Buy THIX ID only.';
COMMENT ON TABLE public.thix_upgrade_payment_settings IS
  'Dedicated bank details for Upgrade Plan payments only.';
