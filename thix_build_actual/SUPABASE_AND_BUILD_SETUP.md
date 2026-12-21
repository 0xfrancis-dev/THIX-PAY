# THIX PAY — configured Supabase copy

The `.env` file in this project is prefilled with the Supabase project URL and publishable key supplied for this setup.

## Build on your computer
1. Extract this ZIP.
2. Open a terminal in the `thix_build_actual` folder (the folder containing `package.json`).
3. Run `npm install`.
4. Run `npm run build`.
5. Upload the CONTENTS of the generated `dist` folder to Netlify Drop.

If you change the Supabase project later, update `.env` and rebuild. Vite reads these values at build time.

## Supabase database setup
Open the Supabase project matching the URL in `.env`, then follow `supabase/SETUP.md` and run the SQL files in the order described there. Do not use a service-role/secret key in `.env`.

## Important limitation found in the supplied source
The included setup guide states that some customer/admin React screens still use a local demo-mode workflow and are not yet wired to the secure database services. Therefore, successful connection/build does NOT by itself mean real customer payments, balances, approvals, or withdrawals are production-ready. Do not use demo approval controls with real funds until those screens are fully connected and tested.

## Account Upgrade benefits update

Before deploying this version, run these SQL files in order in the matching Supabase project:
1. `supabase/thix-upgrade-plans-and-withdrawal-access.sql` (if not already applied)
2. `supabase/thix-account-upgrade-no-new-thix-id.sql`
3. `supabase/thix-account-upgrade-benefits.sql`

The benefits migration creates the five requested plans, account benefit fields, and server-side daily withdrawal cap enforcement. Upgrade approval does not generate a new THIX ID. See `supabase/SETUP.md` for the current limitations of benefit workflows that are not present in the starter app.
