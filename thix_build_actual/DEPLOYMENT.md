# THIX PAY deployment

This ZIP is the **Vite source project**, not a prebuilt static `dist` folder.

## Netlify build settings

- Base directory: leave blank (the project files, including `package.json`, are at the ZIP/project root).
- Build command: `npm run build`
- Publish directory: `dist`
- Node version: `20` (also recorded in `.nvmrc` and `netlify.toml`).

Deploy this project using Netlify's **Import an existing project** flow so Netlify installs the dependencies and runs the build. A source ZIP dropped into the manual Netlify Drop area is not a built site; manual Drop needs the generated `dist` contents. If Netlify says **Dropped files / Didn't finish / Deploy skipped**, that indicates the manual file-drop deployment did not complete, not a Vite compiler error. Retry the upload or use the build settings above.

## Supabase migration required for the new plans

Before testing plan purchases, open Supabase SQL Editor and run:

`supabase/thix-id-tiered-plans.sql`

Run it after the existing THIX ID proof/activation and separate-payment migrations. It adds the selected plan name to orders, removes the old fixed ₦6,500-only restriction, and permits only the five plan/price combinations shown in the customer interface.
