-- THIX PAY: require an approved Account Upgrade plan for every withdrawal.
-- Run this migration in the Supabase SQL Editor after deploying the updated app.

INSERT INTO public.thix_withdrawal_settings (id, require_upgrade, updated_at)
VALUES (1, true, now())
ON CONFLICT (id) DO UPDATE
SET require_upgrade = true,
    updated_at = now();

-- The withdrawal guard functions in the existing THIX PAY migrations read this
-- setting before allowing a withdrawal. The app also blocks submission unless
-- profiles.active_plan_id is populated by an approved Account Upgrade payment.
