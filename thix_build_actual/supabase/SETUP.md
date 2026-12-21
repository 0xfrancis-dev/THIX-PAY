# Supabase setup for THIX PAY

1. Create a Supabase project and open **SQL Editor**.
2. Run `schema.sql` from top to bottom.
3. In Authentication → Providers, enable Email. Configure your site URL and redirect URLs.
4. Add the project URL and anon/publishable key to Netlify environment variables:
   - `VITE_SUPABASE_URL`
   - `VITE_SUPABASE_ANON_KEY`
5. Register your own account through the app and verify the email if confirmation is enabled.
6. In SQL Editor, promote only your verified account to admin:
   ```sql
   update public.profiles set role='admin'
   where email='YOUR_VERIFIED_ADMIN_EMAIL';
   ```
7. Never put the `service_role` key in Netlify or any `VITE_` variable.

## Withdrawal handling (manual)
- `submit_withdrawal` reserves available funds and creates a pending request in one transaction.
- Admin checks the request and manually sends the bank transfer outside THIX PAY.
- Only after confirming the transfer has actually succeeded, admin calls `review_withdrawal(..., 'approved', note)`.
- If not paid, admin chooses `rejected`; the database returns the reserved funds.
- The SQL function rejects repeat decisions and writes an audit log.

## Important current boundary
The starter UI currently includes a local demo-mode workflow. The service layer and secure database functions are supplied here, but the customer/admin React screens still need to be wired to these services before real users can transact. Do not use the demo approval buttons with real customer funds.

### Registration order and profile fields update
After applying the welcome-bonus and referral migrations, run
`thix-registration-order-and-profile-fields.sql`. It stores first name, last name,
country and account status, and preserves the configured welcome bonus and referral
commission logic in the signup trigger.

## Account Upgrade plans and benefits

Run `thix-upgrade-plans-and-withdrawal-access.sql` after the existing schema and THIX ID/payment migrations. Then run `thix-account-upgrade-no-new-thix-id.sql` and finally `thix-account-upgrade-benefits.sql`.

The benefits migration seeds Bronze (₦25,000), Silver (₦35,000), Gold (₦50,000), Platinum (₦75,000) and Diamond (₦100,000). It adds each plan's daily withdrawal cap and benefit description to the plan configuration, applies the selected account level after admin approval, and enforces the daily withdrawal amount cap in the database using the Africa/Lagos calendar day. Diamond has no plan daily cap, but withdrawals remain limited by the available wallet balance and the original activated THIX ID.

Account Upgrade approval never creates a new THIX ID. The user continues to use the original ID issued by Buy THIX ID. Admin Dashboard → Plans allows editing plan names, prices, daily withdrawal caps, benefit labels/details, and visibility. Admin Dashboard → Plans also lists receipts for manual review.

The app displays the active account level and benefit on the wallet and Account Upgrade pages. Platinum's dedicated-support benefit is also highlighted on the Support page. The existing starter project does not contain a video-reward payout engine or a reward-review queue, so Gold's double-video-reward and Bronze's faster-review benefits are stored on the account and displayed, but require those reward workflows to be added before they can alter payout/review processing. Silver's priority-task flag is likewise recorded and displayed; the current task system has no priority-ranking field.

## Staged account access (required update)

After the THIX ID activation and upgrade-plan migrations have been applied, run:

`thix-account-activation-upgrade-withdrawal-gates.sql`

This enforces the intended sequence: (1) Buy THIX ID payment is approved and the user verifies the issued THIX ID; (2) account activation unlocks claims, tasks and upgrade-plan purchases; (3) an approved upgrade plan unlocks withdrawals subject to that plan's expiry and withdrawal quota. Upgrade approval does not activate the base account.
