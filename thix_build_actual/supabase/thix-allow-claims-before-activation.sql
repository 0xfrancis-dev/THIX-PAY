-- THIX PAY: allow every signed-in customer to claim the configured reward,
-- even before THIX ID activation. This does NOT unlock tasks or withdrawals.
-- Run this AFTER the existing THIX PAY upgrade / activation SQL scripts.

CREATE OR REPLACE FUNCTION public.claim_thix_reward()
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_settings public.thix_claim_settings%ROWTYPE;
  v_last timestamptz;
  v_wallet public.wallets%ROWTYPE;
  v_ref text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Sign in is required';
  END IF;

  SELECT * INTO v_settings
  FROM public.thix_claim_settings
  WHERE id = 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Claim settings are not configured';
  END IF;

  -- Serialize claims per user so simultaneous requests cannot bypass cooldown.
  PERFORM pg_advisory_xact_lock(hashtextextended(auth.uid()::text, 0));
  SELECT claimed_at INTO v_last
  FROM public.thix_claims
  WHERE user_id = auth.uid()
  ORDER BY claimed_at DESC
  LIMIT 1;

  IF v_last IS NOT NULL
     AND now() < v_last + make_interval(secs => v_settings.cooldown_seconds) THEN
    RAISE EXCEPTION 'Claim cooldown is still active';
  END IF;

  INSERT INTO public.thix_claims(user_id, amount)
  VALUES (auth.uid(), v_settings.amount);

  UPDATE public.wallets
  SET available = available + v_settings.amount,
      updated_at = now()
  WHERE user_id = auth.uid()
  RETURNING * INTO v_wallet;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Wallet not found';
  END IF;

  v_ref := 'CL-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12));
  INSERT INTO public.transactions(user_id, reference, kind, description, amount, status)
  VALUES (auth.uid(), v_ref, 'credit', 'THIX PAY reward claim', v_settings.amount, 'completed');

  INSERT INTO public.notifications(user_id, title, body)
  VALUES (auth.uid(), 'Reward claimed',
    'Your reward of ₦' || v_settings.amount::text || ' has been credited to your available balance.');

  RETURN v_settings.amount;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_thix_reward() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.claim_thix_reward() TO authenticated;
