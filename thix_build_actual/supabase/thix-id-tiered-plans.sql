-- THIX PAY: tiered THIX ID purchase plans.
-- Run this AFTER thix-id-proof-activation-claims.sql and
-- thix-separate-id-and-upgrade-payments.sql in the Supabase SQL Editor.

ALTER TABLE public.thix_id_orders
  ADD COLUMN IF NOT EXISTS plan_name text;

-- Existing orders remain readable; new purchases use the five displayed plans.
ALTER TABLE public.thix_id_orders
  DROP CONSTRAINT IF EXISTS thix_id_orders_price_check;

DROP POLICY IF EXISTS "thix id owner create pending" ON public.thix_id_orders;
CREATE POLICY "thix id owner create pending"
  ON public.thix_id_orders
  FOR INSERT TO authenticated
  WITH CHECK (
    user_id = auth.uid()
    AND status = 'pending'
    AND thix_id IS NULL
    AND price IN (15000, 25000, 35000, 50000, 75000)
    AND plan_name IN ('Starter', 'Bronze', 'Silver', 'Gold', 'Platinum')
    AND proof_path IS NOT NULL
  );

COMMENT ON COLUMN public.thix_id_orders.plan_name IS
  'THIX ID tier selected by the customer: Starter, Bronze, Silver, Gold or Platinum.';
