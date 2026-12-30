# BioSource VN

Responsive Vietnamese B2B ingredients marketplace, deployed as a static site on GitHub Pages. The frontend source currently lives in `interface/BioSource_VN_final.html`.

## Local preview

Run `npm ci` and `npm run dev`, then open the local Vite URL. Copy `.env.example` to `.env.local` and add the public Supabase URL and anon/publishable key to enable backend connectivity. Without them, backend-dependent features remain unavailable. GitHub Pages only serves the frontend and does not provide a server-side runtime.

## Production architecture

- **Frontend:** static HTML, Tailwind CSS, and browser JavaScript, hosted on GitHub Pages.
- **Authentication and database:** Supabase Auth and Postgres, with row-level security policies enforced by the database.
- **CoA files:** private S3-compatible object storage accessed through signed server-side URLs.
- **Transactional email:** sent by a server-side function; provider credentials must never be embedded in the frontend.

The browser Supabase URL and publishable/anon key are public configuration, not secrets. Access control must be enforced by database RLS and server-side functions, not by hiding controls in the UI. Never place a Supabase service-role key, storage secret, or email-provider key in this repository or frontend.

## GitHub Pages deployment

The workflow in `.github/workflows/pages.yml` publishes the `interface` files and maps `BioSource_VN_final.html` to the site root `index.html` on every push to `main`.

1. In the GitHub repository, open **Settings → Pages** and set the build/deployment source to **GitHub Actions**.
2. Add repository Actions variables `SUPABASE_URL` and `SUPABASE_ANON_KEY` after creating the Supabase project. These are browser-visible public values; do not put server secrets in them.
3. Push to `main` or run the workflow manually under **Actions**.
4. Check the workflow deployment result for the published site URL.

Without those public Supabase variables the static site can still be deployed, but real backend features remain unavailable.

## Supabase setup

Apply migrations in `supabase/migrations/` to the selected Supabase project and deploy the functions in `supabase/functions/`. Set the required Edge Function secrets in Supabase's project settings, not in GitHub Pages or client-side files. Follow the project documentation and function configuration for the required R2/S3 bucket and transactional email provider values.

The application must not be treated as production-ready until database policies, provider secrets, email delivery, storage access, and end-to-end flows have been configured and verified against a real Supabase project.
