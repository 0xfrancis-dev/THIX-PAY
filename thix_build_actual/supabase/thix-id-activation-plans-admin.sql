-- THIX PAY: admin-managed Buy THIX ID plan catalog.
-- The migration has already been applied to the connected THIX PAY Supabase project.
-- This file is included so the same schema and policies can be recreated elsewhere.

CREATE TABLE IF NOT EXISTS public.thix_id_activation_plans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  plan_key text NOT NULL UNIQUE,
  name text NOT NULL,
  price numeric(12,2) NOT NULL CHECK (price >= 0),
  tag text NOT NULL DEFAULT '',
  features jsonb NOT NULL DEFAULT '[]'::jsonb,
  sort_order integer NOT NULL DEFAULT 0,
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.thix_id_activation_plans
  (plan_key,name,price,tag,features,sort_order,active)
VALUES
  ('starter','Starter',15000,'ENTRY LEVEL','["Starter account access"]'::jsonb,1,true),
  ('bronze','Bronze',25000,'POPULAR','["Bronze account access"]'::jsonb,2,true),
  ('silver','Silver',35000,'BALANCED','["Silver account access"]'::jsonb,3,true),
  ('gold','Gold',50000,'ADVANCED','["Gold account access"]'::jsonb,4,true),
  ('platinum','Platinum',75000,'PREMIUM','["Platinum account access"]'::jsonb,5,true)
ON CONFLICT (plan_key) DO NOTHING;

ALTER TABLE public.thix_id_activation_plans ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "signed in users read active thix id plans" ON public.thix_id_activation_plans;
CREATE POLICY "signed in users read active thix id plans"
  ON public.thix_id_activation_plans FOR SELECT TO authenticated
  USING (active OR public.is_admin());
DROP POLICY IF EXISTS "admins manage thix id activation plans" ON public.thix_id_activation_plans;
CREATE POLICY "admins manage thix id activation plans"
  ON public.thix_id_activation_plans FOR ALL TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());
GRANT SELECT, INSERT, UPDATE, DELETE ON public.thix_id_activation_plans TO authenticated;

DROP POLICY IF EXISTS "thix id owner create pending" ON public.thix_id_orders;
CREATE POLICY "thix id owner create pending"
  ON public.thix_id_orders FOR INSERT TO authenticated
  WITH CHECK (
    user_id = auth.uid()
    AND status = 'pending'
    AND thix_id IS NULL
    AND proof_path IS NOT NULL
    AND EXISTS (
      SELECT 1 FROM public.thix_id_activation_plans p
      WHERE p.active = true
        AND p.name = thix_id_orders.plan_name
        AND p.price = thix_id_orders.price
    )
  );

COMMENT ON TABLE public.thix_id_activation_plans IS
  'Admin-managed customer-facing Buy THIX ID plans and prices.';
