begin;

select plan(8);

insert into auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_user_meta_data, created_at, updated_at
)
values
  ('00000000-0000-0000-0000-000000000101', 'authenticated', 'authenticated', 'buyer-pending@test.invalid', '', now(),
    '{"requested_role":"buyer","full_name":"Pending buyer","phone":"0900000001","organization_name":"Pending buyer fixture","tax_id":"TEST-101","address":"Test address"}', now(), now()),
  ('00000000-0000-0000-0000-000000000102', 'authenticated', 'authenticated', 'buyer-verified@test.invalid', '', now(),
    '{"requested_role":"buyer","full_name":"Verified buyer","phone":"0900000002","organization_name":"Verified buyer fixture","tax_id":"TEST-102","address":"Test address"}', now(), now()),
  ('00000000-0000-0000-0000-000000000103', 'authenticated', 'authenticated', 'supplier@test.invalid', '', now(),
    '{"requested_role":"supplier","full_name":"Test supplier","phone":"0900000003","organization_name":"Verified supplier fixture","tax_id":"TEST-103","address":"Test address"}', now(), now());

select is((select count(*) from public.profiles
  where user_id = '00000000-0000-0000-0000-000000000101'), 1::bigint,
  'auth signup creates a profile');
select is((select kyb_status from public.organizations
  where created_by = '00000000-0000-0000-0000-000000000101'), 'pending',
  'new organizations always start with pending KYB');

update public.organizations
set kyb_status = 'verified'
where created_by = '00000000-0000-0000-0000-000000000102'
   or created_by = '00000000-0000-0000-0000-000000000103';

set local role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000103', true);
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000000103","role":"authenticated"}', true);

insert into public.products (id, supplier_org_id, name, status)
select '00000000-0000-0000-0000-000000000301', organization_id, 'Test ingredient', 'published'
from public.memberships
where user_id = '00000000-0000-0000-0000-000000000103' and role = 'supplier';
insert into public.offers (id, product_id, supplier_org_id, price, currency, minimum_order_quantity)
select '00000000-0000-0000-0000-000000000401', p.id, p.supplier_org_id, 125.5000, 'VND', 1
from public.products p
where p.id = '00000000-0000-0000-0000-000000000301';

select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000101', true);
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000000101","role":"authenticated"}', true);
select is((select count(*) from public.offers), 0::bigint, 'pending buyer cannot read supplier pricing');

reset role;
update public.organizations set kyb_status = 'verified'
where created_by = '00000000-0000-0000-0000-000000000101';
set local role authenticated;
select is((select count(*) from public.offers), 1::bigint, 'verified buyer can read an active published offer');

select * from public.join_group_buy_pool(
  '00000000-0000-0000-0000-000000000301', 2, 25, 'kg', null
);
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000102', true);
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000000102","role":"authenticated"}', true);
select * from public.join_group_buy_pool(
  '00000000-0000-0000-0000-000000000301', 3, 25, 'kg', null
);
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000000101', true);
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000000101","role":"authenticated"}', true);
select is((select count(*) from public.pool_participants), 1::bigint,
  'buyers cannot read other buyers'' pool participant rows');
select is((select total_quantity from public.get_group_buy_pool_progress(array(
  select id from public.group_buy_pools
  where product_id = '00000000-0000-0000-0000-000000000301'
))), 5::numeric, 'authorized buyers can read aggregate pool progress');

insert into public.orders (
  id, buyer_org_id, supplier_org_id, offer_id, quantity, unit_price, currency, status, created_by
)
values (
  '00000000-0000-0000-0000-000000000501',
  (select organization_id from public.memberships where user_id = '00000000-0000-0000-0000-000000000101' and role = 'buyer'),
  (select organization_id from public.memberships where user_id = '00000000-0000-0000-0000-000000000103' and role = 'supplier'),
  '00000000-0000-0000-0000-000000000401',
  2, 1, 'USD', 'completed', '00000000-0000-0000-0000-000000000101'
);
select is((select unit_price from public.orders where id = '00000000-0000-0000-0000-000000000501'), 125.5000::numeric, 'order price is snapshotted from the offer');
select is((select status from public.orders where id = '00000000-0000-0000-0000-000000000501'), 'requested', 'buyer cannot choose the initial order status');

select * from finish();
rollback;
