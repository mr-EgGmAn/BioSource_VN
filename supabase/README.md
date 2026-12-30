# Supabase backend

The production catalog intentionally starts empty. Before connecting the frontend, create a Supabase project, apply `migrations/20261230120000_marketplace_foundation.sql`, configure the external services, and deploy both Edge Functions. The migration creates organizations and memberships, products/offers, group-buy pools, RFQs/quotes, orders, sample requests, private CoA metadata, audit history, and a transactional email outbox.

The database enforces organization roles, KYB status, pricing access, and valid order/sample transitions. Signup creates a `pending` organization and membership; authenticated clients cannot approve KYB or directly write CoA object keys, email jobs, or audit rows. KYB review is an operator-only database operation; there is no review UI.

The production migration contains no catalog/user seed data. Prototype/demo records are not imported; the only fixtures are fictional test-only users and a product/offer in `tests/database/marketplace_rls.test.sql`, rolled back with the test transaction.

## Database and function contracts

- `organizations` stores company identity and service-managed `kyb_status` (`pending`, `verified`, `flagged`); `memberships` binds an Auth user to one organization as `buyer` or `supplier`. KYB cannot be changed through the authenticated client grants.
- `products` contains catalog fields and publication state. Public/anonymous reads see published product fields only; `offers` contains price/MOQ and is readable only by the owning supplier organization or a buyer with a verified organization.
- `group_buy_pools` and `pool_participants` persist buyer pools/contributions; `rfqs` and `rfq_quotes` persist requests, confidential supplier quotes, and access for the requesting buyer organization.
- `orders` are non-payment purchase requests. Insert terms are snapshotted from an active offer, checked against MOQ, and start in `requested`; only permitted buyer/supplier status transitions are accepted.
- `sample_requests` stores recipient and delivery details and is visible only to its buyer and supplier organizations. `audit_logs` is append-only to clients and readable by each affected organization. `email_outbox` is service-role-only.
- `coa_documents` stores metadata and an opaque R2 object key; client writes are blocked. The bucket itself must remain private.

`coa-signed-url` accepts authenticated `POST` JSON:

```json
{"action":"upload","organization_id":"<supplier-org-uuid>","product_id":"<product-uuid>","offer_id":"<optional-offer-uuid>","file_name":"lot-coa.pdf","content_type":"application/pdf","file_size_bytes":12345,"lot_number":"LOT-123","expiry_date":"2027-12-31"}
```

Upload returns `{ "document_id", "url", "method": "PUT", "content_type", "expires_in": 60 }`. Download accepts `{"action":"download","document_id":"<document-uuid>"}` and returns `{ "url", "expires_in": 60 }` only when the caller can select that document under RLS.

`lot_number` and `expiry_date` are optional. After the browser uploads the bytes with the returned PUT URL, it must call `{"action":"complete","document_id":"<document-uuid>"}` with its authenticated session. The function checks the actual R2 object size and content type before marking the record ready. Only ready documents can be downloaded by verified buyers or their owning supplier. The URL remains reusable until expiry, so the download function rechecks the object metadata before signing a GET URL.

`dispatch-email` accepts a trusted server-side `POST` carrying the exact Supabase service-role bearer token; the request body is ignored. It claims up to 20 queued rows via `claim_email_outbox(p_limit integer default 20)`, looks up each recipient from Auth, sends one of the fixed Resend templates, and returns `{ "claimed", "sent", "failed" }`. Database triggers enqueue `order_created`, `order_status_changed`, `sample_request_created`, `rfq_created`, `rfq_quote_created`, `pool_participant_created`, and `pool_status_changed` notices; no caller-supplied recipient address or arbitrary email body is accepted.

## Project deployment and KYB operations

From the repository root, link the project and apply the migration:

```powershell
supabase link --project-ref <project-ref>
supabase db push
supabase functions deploy coa-signed-url
supabase functions deploy dispatch-email
```

Set `R2_ACCOUNT_ID`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, `R2_BUCKET`, `RESEND_API_KEY`, and `EMAIL_FROM` as Supabase Edge Function secrets. `SUPABASE_URL`, `SUPABASE_ANON_KEY`, and `SUPABASE_SERVICE_ROLE_KEY` are provided by Supabase. Never place the service-role key or provider credentials in GitHub variables or the browser. The Pages workflow needs only the public `SUPABASE_URL` and `SUPABASE_ANON_KEY` repository variables.

New accounts remain unable to create marketplace transactions until an authorized operator completes KYB review in the Supabase SQL editor or an approved internal process. Verify the legal entity documents outside the application, record the reviewer and review date, then update only the selected organization from `pending` to `verified` (or `flagged`). Do not expose service-role credentials or create a public KYB approval endpoint. Maintain an auditable internal record of each review.

The outbox worker is not scheduled by this repository. Configure a trusted server-side scheduler to invoke `dispatch-email` and monitor failures/retries before enabling notification-dependent production journeys.

Run the focused RLS and order-pricing checks against a local Supabase database with:

```powershell
supabase start
supabase test db
```

## Edge Functions

Deploy `coa-signed-url` and `dispatch-email`. Set server-side function secrets in the Supabase Dashboard or with the CLI using an environment file stored outside this repository (never expose them in the browser or commit them):

Required R2 secrets: `R2_ACCOUNT_ID`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`, `R2_BUCKET`. Required email secrets: `RESEND_API_KEY`, `EMAIL_FROM`.

Supabase supplies `SUPABASE_URL`, `SUPABASE_ANON_KEY`, and `SUPABASE_SERVICE_ROLE_KEY` to Edge Functions. `R2_S3_ENDPOINT` is optional if using the standard Cloudflare R2 endpoint. Keep the bucket private and use a narrowly scoped R2 key. The upload function issues 60-second PUT URLs, records metadata as pending, and verifies the actual object size/type before publishing it. It accepts PDF/JPEG/PNG up to 10 MiB but does not virus-scan uploads. Configure R2 bucket CORS for the deployed Pages origin, `PUT`, and the `Content-Type` request header. Add malware scanning and retention controls before production use.

Order, sample, and RFQ inserts enqueue notification jobs transactionally. Invoke `dispatch-email` from a trusted scheduler/worker using the service-role bearer token; it is deliberately not callable by ordinary signed-in users. Configure retries/monitoring for the outbox. Delivery is at-least-once if the provider accepts a message but the database update fails, so duplicate email is possible. Only fixed templates are sent and recipient addresses are looked up from Supabase Auth.

The migration intentionally contains no payment/escrow, document OCR/LLM, or admin UI. No external service credentials are included, and these functions are not deployed by this change.
