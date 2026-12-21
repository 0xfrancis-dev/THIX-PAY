# THIX PAY — Install dependencies and build locally

This archive contains the complete React/Vite source project. It is intended for a computer with Node.js and npm installed.

## Requirements
- Node.js 20 or newer (Node.js 20 LTS recommended)
- npm (included with Node.js)
- Internet access during dependency installation

## Windows
1. Extract this ZIP to a folder, for example `C:\\Projects\\thix-pay`.
2. Open that folder in Command Prompt or PowerShell.
3. Run:

   ```powershell
   node --version
   npm --version
   npm install
   npm run build
   ```

## macOS / Linux
1. Extract the ZIP and open Terminal in the extracted `thix-pay` folder.
2. Run:

   ```bash
   node --version
   npm --version
   npm install
   npm run build
   ```

## Expected result
A `dist` folder will be created after `npm run build` completes successfully. Upload the **contents of `dist`** to Netlify Drop (not this source ZIP).

## Run locally for testing

```bash
npm run dev
```

Vite will print a local development URL.

## Supabase environment
Copy `.env.example` to `.env` and fill in the project's Supabase URL and publishable/anon key before testing authenticated features. Never put a Supabase service-role key in this frontend project.

## If installation fails
- Confirm `node --version` reports v20 or newer.
- Confirm the computer has internet access and can reach `https://registry.npmjs.org/`.
- Retry with `npm install`.
- If npm reports a cache issue, run `npm cache clean --force` and retry.

The ZIP includes source and dependency declarations, not `node_modules` or a prebuilt `dist` folder. Those are generated on your computer by the commands above.

## THIX ID activation plan administration update

Before deploying this update, open the Supabase project SQL Editor and run:

`supabase/thix-id-activation-plans-admin.sql`

This creates the admin-managed THIX ID activation plan table, seeds the current Starter, Bronze, Silver, Gold and Platinum plans, and restricts plan edits to administrators. The customer Buy THIX ID page reads active plans from this table. In the Admin dashboard, open **THIX ID plans** to edit each plan's name, activation price, label, benefits, display order and availability.

The landing page now has its own header with the THIX PAY brand, Log in and Create account actions. This header is rendered only on the landing page.


## Allow claims before THIX ID activation

To let signed-in customers claim the configured wallet reward even before activating their THIX ID, run `supabase/thix-allow-claims-before-activation.sql` in the Supabase SQL Editor after the existing THIX PAY activation/upgrade SQL scripts. This change only removes the activation requirement from reward claims; withdrawal and task activation restrictions remain in place. The claim cooldown and amount configured by the admin dashboard continue to apply.

## THIX ID two-stage activation and withdrawal ID gate (new)

Before deploying this update, open the Supabase SQL Editor and run:

`supabase/thix-id-paid-activation-flow.sql`

This migration adds a separately configurable THIX ID activation fee and bank account, activation-fee receipt requests, admin approval/rejection RPCs, and a server-side activation check. It also requires the exact active upgrade THIX ID on every withdrawal request. The admin configures the activation fee and bank details under **Admin → Payments** and reviews activation receipts under **Admin → Requests**.

After the migration succeeds, install dependencies and build the Vite project:

```bash
npm install
npm run build
```

Deploy the generated `dist` folder to Netlify. The source archive itself is not a prebuilt `dist` deployment.
