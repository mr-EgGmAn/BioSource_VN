# BioSource VN

Responsive Vietnamese B2B marketplace frontend for ingredient buyers and suppliers. The source page is [interface/BioSource_VN_final.html](./interface/BioSource_VN_final.html); its browser-side Supabase integration is in [interface/biosource-client.js](./interface/biosource-client.js).

## Local setup

```powershell
npm ci
Copy-Item .env.example .env.local
npm run dev
```

Set `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` in `.env.local` to connect a configured Supabase project. The browser-visible anon/publishable key is public configuration, not a secret. Without these values, the site reports that backend services are unavailable and shows an empty catalog. Run `npm test` and `npm run build` for local checks.

## Architecture and current behavior

- **Frontend:** Vite-built static site hosted on GitHub Pages. Pages does not run server-side code.
- **Auth and persistent marketplace data:** Supabase Auth and Postgres; KYB, roles, pricing visibility, and permitted state transitions are enforced by database policies and triggers.
- **CoA files:** private R2/S3-compatible storage, with short-lived signed URLs issued by the `coa-signed-url` Edge Function.
- **Notifications:** database outbox plus the `dispatch-email` Edge Function and Resend. A trusted scheduler must invoke the worker; browser clients cannot send mail directly.
- **Production data:** the catalog starts empty. No prototype accounts, passwords, listings, orders, pools, or sample requests are imported. New organizations start in `pending` KYB status. KYB review is an operator task; there is no admin UI.

Do not treat the application as production-ready until the Supabase migration and functions are deployed, KYB operations are established, R2 and email services are configured, and the flows have been verified against the real project. See [supabase/README.md](./supabase/README.md) for backend setup, secrets, and operational requirements.

Never put a Supabase service-role key, R2 credential, or Resend key in frontend code, GitHub Pages variables, or Git history.

## GitHub Pages

The workflow at [.github/workflows/pages.yml](./.github/workflows/pages.yml) runs tests, builds the static site, and deploys it to GitHub Pages when changes are pushed to `main`.

1. The workflow attempts to enable GitHub Pages automatically. If repository permissions prevent it, open **Settings → Pages** and select **GitHub Actions** as the deployment source.
2. Add Actions repository variables `SUPABASE_URL` and `SUPABASE_ANON_KEY` to configure the browser client. These values are public; keep all server credentials in Supabase Edge Function secrets.
3. Push to `main` or run the workflow manually under **Actions**.
4. Confirm the deployment job succeeds and use its published URL to verify the site.

The frontend can be deployed without Supabase variables, but authentication and persistent marketplace actions will be unavailable.
