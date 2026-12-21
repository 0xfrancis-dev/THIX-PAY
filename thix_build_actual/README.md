# THIX PAY — Netlify + Supabase

A responsive, mobile-first THIX PAY interface with a fixed five-item bottom navigation, no sidebar, and a site-wide Light / Dark / System appearance selector.

## Stack
- React + Vite
- Tailwind configuration retained in the project
- Supabase Auth, Postgres and Row Level Security
- Netlify static hosting

## Main experience
- Public landing page and Supabase registration / login
- Wallet overview with available and pending amounts from Supabase
- Tasks loaded from active database tasks and task submissions
- Support ticket form (requires the included support-ticket SQL upgrade)
- Transaction and withdrawal history
- Referral page placeholder until a real funded referral programme is configured
- Withdrawal submission through the `submit_withdrawal` database RPC
- Profile with Light / Dark / System theme selection applied across all pages
- Admin withdrawal review through the `review_withdrawal` RPC for verified admin profiles

## Important financial behaviour
- New wallets start at ₦0.00. No fabricated welcome credits or guaranteed earnings are shown.
- Rewards must only be credited when funded and approved through a trusted server-side process.
- No paid key, membership or fee is required to release a user's existing balance.
- Withdrawal approval must only be recorded after the manual bank transfer has actually been sent.
- Never expose a Supabase service-role key in frontend environment variables.

## Setup
1. Install Node.js 20 or newer.
2. Run `npm install`.
3. Copy `.env.example` to `.env` and set `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` (the publishable/anon key only).
4. In Supabase SQL Editor, run `supabase/schema.sql` if this is a new project.
5. Run `supabase/upgrade.sql` to create the support ticket and THIX ID purchase tables and policies.
6. Run `npm run build` to build the site.
7. Deploy the repository to Netlify. Build command: `npm run build`; publish directory: `dist`.

## Admin setup
Create an account normally, verify its email, then promote the intended administrator from Supabase SQL Editor:

```sql
update public.profiles
set role = 'admin'
where email = 'THE_VERIFIED_ADMIN_EMAIL';
```

The admin dashboard appears on that account's Profile page. Admin approval must follow an actual bank transfer.

## Theme behaviour
The appearance selector is available on Profile. Light, Dark and System choices are saved in browser local storage and applied through the root theme variables to the landing page, authentication screens and signed-in pages.


## THIX ID purchase and activation
The dashboard includes a **Buy THIX ID** tile with a fixed one-time price of **₦6,500**. A signed-in customer submits a payment reference after paying through the official payment channel configured by the business. The request appears in the admin dashboard. An administrator verifies the payment, enters the unique THIX ID, and confirms activation. Customers can see the request status and their activated ID.

Before launch, publish your official payment instructions and make sure customers can obtain a transaction reference. The app does not collect card/bank credentials or process payments itself; payment verification and ID assignment are manual.


## THIX ID purchase, activation and claim upgrade

1. Run `supabase/upgrade.sql` in the Supabase SQL Editor (after `schema.sql`).
2. Sign in with an administrator account and open Profile → Admin dashboard.
3. Enter the official bank name, account name and account number under Official THIX ID payment account.
4. Set the reward amount and cooldown in Claim reward settings.
5. Customers pay ₦6,500, upload a receipt and enter their payment reference. Admins open the receipt and select Confirm payment & generate THIX ID.
6. The generated ID is sent to the customer through Notifications and shown on Buy THIX ID. The customer pastes it into the verification field to activate the account.
7. Withdrawal requests are blocked by the database until activation is complete. Claim credits and cooldown are enforced atomically by the database.

Payment proof uploads use the private `thix-payment-proofs` Storage bucket. Allowed files: JPG, PNG, WEBP and PDF, up to 5 MB.

## Registration phone, referral and welcome bonus update

After applying the existing Supabase schema and THIX ID activation SQL, run
`supabase/thix-registration-welcome-bonus.sql` in the Supabase SQL Editor.
This migration adds the phone number and optional referral code to customer
profiles, credits the configured welcome bonus to the wallet on account creation,
records a completed wallet transaction and notification, and creates an admin
setting for the bonus amount (default: NGN 1,000). The registration screen and
animated welcome confirmation are included in the frontend update.

The welcome bonus is credited by the database trigger exactly once per account;
the popup is only a confirmation and does not itself change the wallet balance.
Existing accounts are not retroactively credited.


### Referral programme and bonus settings

After running the base schema and the registration/welcome-bonus migration, run `supabase/thix-referral-program-and-admin-settings.sql` in the Supabase SQL Editor. The migration creates each member's unique referral code, records valid referral signups, credits the configured commission once per referred account, and preserves the welcome-bonus trigger. The admin dashboard lets administrators edit both the new-user welcome bonus and the referral commission (default ₦5,500).

## Pastel glass theme and motion

The customer experience now uses the reference-inspired mint, pale blue and warm-cream background, translucent white glass cards, soft blur, and the yellow reward action. The same visual tokens are applied to the customer and admin workspaces while preserving the THIX PAY green identity and separate admin navigation.

Lottie animations are bundled in the frontend for loading and success states (welcome bonus, sign-in, reward claim and THIX ID activation). Framer Motion remains available for page and micro-interaction transitions. The Rive React runtime is also integrated as an optional success-animation renderer: set `VITE_THIX_RIVE_SUCCESS_URL` to a hosted `.riv` asset to use it in the welcome animation. If the variable is blank, the bundled Lottie success animation is used automatically. No external Rive asset is included in this project.

## Support centre settings

Run `supabase/thix-support-settings.sql` once in the Supabase SQL Editor. This creates the single-row `thix_support_settings` table and policies: signed-in customers can read the contact details, while administrators can manage them through the Admin dashboard → Support section. Enter the official support email, Telegram URL, WhatsApp channel URL, and security reminder there. The customer Help Centre reads those saved values automatically.

The authenticated dashboard also includes subtle, decorative floating ₦1,000-note motifs. They are visual decoration only and do not represent wallet funds or payments.


## Tiered THIX ID purchase plans

The Buy THIX ID page first shows five selectable plans: Starter (₦15,000), Bronze (₦25,000), Silver (₦35,000), Gold (₦50,000) and Platinum (₦75,000). After choosing a plan, the customer sees the configured THIX ID bank details, the exact selected amount, a payment-reference field and receipt upload. The admin request list shows the selected plan and amount.

Before deploying this frontend update, run `supabase/thix-id-tiered-plans.sql` in Supabase SQL Editor after the existing THIX ID proof/activation and separate-payment migrations. This removes the previous fixed ₦6,500 order-price restriction and updates the customer insert policy to accept only the five plan names and matching price values. Existing orders are retained.


See `DEPLOYMENT.md` for the correct Netlify build settings and the required Supabase migration for tiered THIX ID plans. The project ZIP has `package.json` and `netlify.toml` at its root.
