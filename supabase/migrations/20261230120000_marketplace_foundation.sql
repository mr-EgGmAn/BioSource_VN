create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to anon, authenticated, service_role;

create table public.organizations (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 2 and 200),
  tax_id text not null check (length(trim(tax_id)) between 5 and 32),
  address text not null check (length(trim(address)) between 1 and 1000),
  kyb_status text not null default 'pending'
    check (kyb_status in ('pending', 'verified', 'flagged')),
  kyb_reviewed_by uuid references auth.users(id) on delete set null,
  kyb_reviewed_at timestamptz,
  kyb_review_note text,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now()
);

create table public.profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null check (length(trim(full_name)) between 1 and 200),
  phone text not null check (length(trim(phone)) between 1 and 64),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.memberships (
  organization_id uuid not null references public.organizations(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  role text not null check (role in ('buyer', 'supplier')),
  created_at timestamptz not null default now(),
  primary key (organization_id, user_id)
);

create index memberships_user_id_idx on public.memberships(user_id);

create function private.handle_new_auth_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_metadata jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_role text := v_metadata ->> 'requested_role';
  v_organization_id uuid;
begin
  if v_role is null or v_role not in ('buyer', 'supplier')
    or length(trim(coalesce(v_metadata ->> 'full_name', ''))) not between 1 and 200
    or length(trim(coalesce(v_metadata ->> 'phone', ''))) not between 1 and 64
    or length(trim(coalesce(v_metadata ->> 'organization_name', ''))) not between 2 and 200
    or length(trim(coalesce(v_metadata ->> 'tax_id', ''))) not between 5 and 32
    or length(trim(coalesce(v_metadata ->> 'address', ''))) not between 1 and 1000 then
    raise exception 'Required registration details are missing or invalid';
  end if;

  insert into public.profiles (user_id, full_name, phone)
  values (new.id, trim(v_metadata ->> 'full_name'), trim(v_metadata ->> 'phone'));

  insert into public.organizations (name, tax_id, address, created_by)
  values (
    trim(v_metadata ->> 'organization_name'),
    trim(v_metadata ->> 'tax_id'),
    trim(v_metadata ->> 'address'),
    new.id
  )
  returning id into v_organization_id;

  insert into public.memberships (organization_id, user_id, role)
  values (v_organization_id, new.id, v_role);
  return new;
end;
$$;

create trigger auth_user_marketplace_setup
after insert on auth.users
for each row execute function private.handle_new_auth_user();

create function private.is_org_creator(p_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.organizations o
    where o.id = p_organization_id and o.created_by = (select auth.uid())
  );
$$;

create function private.is_org_member(p_organization_id uuid, p_role text default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.memberships m
    where m.organization_id = p_organization_id
      and m.user_id = (select auth.uid())
      and (p_role is null or m.role = p_role)
  );
$$;

create function private.is_verified_buyer()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.memberships m
    join public.organizations o on o.id = m.organization_id
    where m.user_id = (select auth.uid())
      and m.role = 'buyer'
      and o.kyb_status = 'verified'
  );
$$;

create function private.is_verified_buyer_org(p_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.memberships m
    join public.organizations o on o.id = m.organization_id
    where m.organization_id = p_organization_id
      and m.user_id = (select auth.uid())
      and m.role = 'buyer'
      and o.kyb_status = 'verified'
  );
$$;

create function private.is_verified_supplier(p_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.memberships m
    join public.organizations o on o.id = m.organization_id
    where m.organization_id = p_organization_id
      and m.user_id = (select auth.uid())
      and m.role = 'supplier'
      and o.kyb_status = 'verified'
  );
$$;

create function private.organization_is_verified(p_organization_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.organizations o
    where o.id = p_organization_id
      and o.kyb_status = 'verified'
  );
$$;

revoke all on function private.is_org_creator(uuid) from public, anon;
revoke all on function private.is_org_member(uuid, text) from public, anon;
revoke all on function private.is_verified_buyer() from public, anon;
revoke all on function private.is_verified_buyer_org(uuid) from public, anon;
revoke all on function private.is_verified_supplier(uuid) from public, anon;
revoke all on function private.organization_is_verified(uuid) from public;
revoke all on function private.handle_new_auth_user() from public, anon, authenticated;
grant execute on function private.is_org_creator(uuid) to authenticated;
grant execute on function private.is_org_member(uuid, text) to authenticated;
grant execute on function private.is_verified_buyer() to authenticated;
grant execute on function private.is_verified_buyer_org(uuid) to authenticated;
grant execute on function private.is_verified_supplier(uuid) to authenticated;
grant execute on function private.organization_is_verified(uuid) to anon, authenticated;
grant execute on function private.is_org_member(uuid, text) to anon;

create table public.products (
  id uuid primary key default gen_random_uuid(),
  supplier_org_id uuid not null references public.organizations(id) on delete restrict,
  name text not null check (length(trim(name)) between 1 and 200),
  cas_number text,
  description text,
  specifications jsonb not null default '{}'::jsonb,
  status text not null default 'draft' check (status in ('draft', 'published', 'archived')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (id, supplier_org_id)
);

create index products_supplier_status_idx on public.products(supplier_org_id, status);

create table public.offers (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete restrict,
  supplier_org_id uuid not null references public.organizations(id) on delete restrict,
  price numeric(18, 4) not null check (price > 0),
  currency text not null default 'VND' check (currency ~ '^[A-Z]{3}$'),
  minimum_order_quantity numeric(18, 4) not null check (minimum_order_quantity > 0),
  quantity_unit text not null default 'kg' check (length(trim(quantity_unit)) between 1 and 32),
  lead_time_days integer check (lead_time_days is null or lead_time_days >= 0),
  terms text,
  status text not null default 'active' check (status in ('active', 'inactive')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint offers_product_supplier_unique unique (product_id, supplier_org_id),
  constraint offers_product_owner_fk foreign key (product_id, supplier_org_id)
    references public.products(id, supplier_org_id) deferrable initially immediate
);

create index offers_product_status_idx on public.offers(product_id, status);
create index offers_supplier_status_idx on public.offers(supplier_org_id, status);

create table public.group_buy_pools (
  id uuid primary key default gen_random_uuid(),
  buyer_org_id uuid not null references public.organizations(id) on delete restrict,
  product_id uuid not null references public.products(id) on delete restrict,
  target_quantity numeric(18, 4) not null check (target_quantity > 0),
  quantity_unit text not null default 'kg' check (length(trim(quantity_unit)) between 1 and 32),
  status text not null default 'collecting' check (status in ('collecting', 'closed', 'cancelled')),
  expires_at timestamptz,
  note text,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index group_buy_pools_buyer_idx on public.group_buy_pools(buyer_org_id, status);
create index group_buy_pools_product_idx on public.group_buy_pools(product_id, status);
create unique index group_buy_pools_one_collecting_product_idx
  on public.group_buy_pools(product_id) where status = 'collecting';

create table public.pool_participants (
  id uuid primary key default gen_random_uuid(),
  pool_id uuid not null references public.group_buy_pools(id) on delete cascade,
  buyer_org_id uuid not null references public.organizations(id) on delete restrict,
  quantity numeric(18, 4) not null check (quantity > 0),
  note text,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  unique (pool_id, buyer_org_id)
);

create function private.is_pool_participant(p_pool_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.pool_participants pp
    join public.memberships m on m.organization_id = pp.buyer_org_id
    where pp.pool_id = p_pool_id
      and m.user_id = (select auth.uid())
      and m.role = 'buyer'
  );
$$;

revoke all on function private.is_pool_participant(uuid) from public, anon;
grant execute on function private.is_pool_participant(uuid) to authenticated;

create table public.rfqs (
  id uuid primary key default gen_random_uuid(),
  buyer_org_id uuid not null references public.organizations(id) on delete restrict,
  title text not null check (length(trim(title)) between 1 and 200),
  specifications jsonb not null default '{}'::jsonb,
  requested_quantity numeric(18, 4) not null check (requested_quantity > 0),
  quantity_unit text not null default 'kg' check (length(trim(quantity_unit)) between 1 and 32),
  deadline date,
  status text not null default 'open' check (status in ('open', 'closed', 'cancelled')),
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index rfqs_buyer_status_idx on public.rfqs(buyer_org_id, status);

create table public.rfq_quotes (
  id uuid primary key default gen_random_uuid(),
  rfq_id uuid not null references public.rfqs(id) on delete cascade,
  supplier_org_id uuid not null references public.organizations(id) on delete restrict,
  price numeric(18, 4) not null check (price > 0),
  currency text not null default 'VND' check (currency ~ '^[A-Z]{3}$'),
  minimum_order_quantity numeric(18, 4) check (minimum_order_quantity is null or minimum_order_quantity > 0),
  lead_time_days integer check (lead_time_days is null or lead_time_days >= 0),
  terms text,
  status text not null default 'submitted' check (status in ('submitted', 'withdrawn')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (rfq_id, supplier_org_id)
);

create index rfq_quotes_supplier_idx on public.rfq_quotes(supplier_org_id);

create table public.orders (
  id uuid primary key default gen_random_uuid(),
  buyer_org_id uuid not null references public.organizations(id) on delete restrict,
  supplier_org_id uuid not null references public.organizations(id) on delete restrict,
  offer_id uuid not null references public.offers(id) on delete restrict,
  product_name_snapshot text not null,
  cas_number_snapshot text,
  quantity numeric(18, 4) not null check (quantity > 0),
  unit_price numeric(18, 4) not null check (unit_price > 0),
  currency text not null check (currency ~ '^[A-Z]{3}$'),
  status text not null default 'requested'
    check (status in ('requested', 'accepted', 'rejected', 'processing', 'shipped', 'completed', 'cancelled')),
  buyer_note text,
  supplier_note text,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index orders_buyer_created_idx on public.orders(buyer_org_id, created_at desc);
create index orders_supplier_created_idx on public.orders(supplier_org_id, created_at desc);

create table public.sample_requests (
  id uuid primary key default gen_random_uuid(),
  buyer_org_id uuid not null references public.organizations(id) on delete restrict,
  supplier_org_id uuid not null references public.organizations(id) on delete restrict,
  product_id uuid not null references public.products(id) on delete restrict,
  recipient_name text not null check (length(trim(recipient_name)) between 1 and 200),
  recipient_phone text not null check (length(trim(recipient_phone)) between 1 and 64),
  delivery_address text not null check (length(trim(delivery_address)) between 1 and 1000),
  product_name_snapshot text not null,
  note text,
  supplier_note text,
  status text not null default 'requested'
    check (status in ('requested', 'accepted', 'rejected', 'shipped', 'completed', 'cancelled')),
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index sample_requests_buyer_idx on public.sample_requests(buyer_org_id, created_at desc);
create index sample_requests_supplier_idx on public.sample_requests(supplier_org_id, created_at desc);

create table public.coa_documents (
  id uuid primary key default gen_random_uuid(),
  supplier_org_id uuid not null references public.organizations(id) on delete restrict,
  product_id uuid not null references public.products(id) on delete restrict,
  offer_id uuid references public.offers(id) on delete restrict,
  object_key text not null unique,
  file_name text not null check (length(trim(file_name)) between 1 and 255),
  lot_number text,
  expiry_date date,
  content_type text not null check (content_type in ('application/pdf', 'image/jpeg', 'image/png')),
  file_size_bytes bigint not null check (file_size_bytes between 1 and 10485760),
  upload_status text not null default 'pending'
    check (upload_status in ('pending', 'ready', 'rejected')),
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now()
);

create index coa_documents_product_idx on public.coa_documents(product_id);
create index coa_documents_supplier_idx on public.coa_documents(supplier_org_id);

create table public.audit_logs (
  id bigint generated always as identity primary key,
  organization_id uuid not null references public.organizations(id) on delete restrict,
  actor_user_id uuid references auth.users(id) on delete set null,
  entity_type text not null,
  entity_id uuid not null,
  action text not null,
  old_data jsonb,
  new_data jsonb,
  created_at timestamptz not null default now()
);

create index audit_logs_org_created_idx on public.audit_logs(organization_id, created_at desc);

create table public.email_outbox (
  id bigint generated always as identity primary key,
  recipient_user_id uuid not null references auth.users(id) on delete cascade,
  template text not null check (template in (
    'order_created',
    'order_status_changed',
    'sample_request_created',
    'rfq_created',
    'rfq_quote_created',
    'pool_participant_created',
    'pool_status_changed'
  )),
  payload jsonb not null default '{}'::jsonb,
  status text not null default 'pending' check (status in ('pending', 'processing', 'sent', 'failed')),
  attempts integer not null default 0,
  next_attempt_at timestamptz not null default now(),
  locked_at timestamptz,
  sent_at timestamptz,
  last_error text,
  created_at timestamptz not null default now()
);

create index email_outbox_pending_idx on public.email_outbox(status, next_attempt_at);

create view public.catalog_suppliers
with (security_invoker = false)
as
select o.id as organization_id, o.name as supplier_name
from public.organizations o
where o.kyb_status = 'verified'
  and exists (
    select 1
    from public.products p
    where p.supplier_org_id = o.id and p.status = 'published'
  );

grant select on public.catalog_suppliers to anon, authenticated;

create function private.touch_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

create trigger products_touch_updated_at before update on public.products
for each row execute function private.touch_updated_at();
create trigger offers_touch_updated_at before update on public.offers
for each row execute function private.touch_updated_at();
create trigger pools_touch_updated_at before update on public.group_buy_pools
for each row execute function private.touch_updated_at();
create trigger rfqs_touch_updated_at before update on public.rfqs
for each row execute function private.touch_updated_at();
create trigger rfq_quotes_touch_updated_at before update on public.rfq_quotes
for each row execute function private.touch_updated_at();
create trigger orders_touch_updated_at before update on public.orders
for each row execute function private.touch_updated_at();
create trigger sample_requests_touch_updated_at before update on public.sample_requests
for each row execute function private.touch_updated_at();

create function private.guard_offer()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.products p
    where p.id = new.product_id and p.supplier_org_id = new.supplier_org_id
  ) then
    raise exception 'Offer supplier must own the selected product';
  end if;
  if not private.is_verified_supplier(new.supplier_org_id) then
    raise exception 'Only a KYB-verified supplier member can manage offers';
  end if;
  return new;
end;
$$;

create trigger offers_guard before insert or update on public.offers
for each row execute function private.guard_offer();

create function private.guard_product_owner()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and new.supplier_org_id is distinct from old.supplier_org_id then
    raise exception 'Product ownership cannot be changed';
  end if;
  if not private.is_verified_supplier(new.supplier_org_id) then
    raise exception 'Only a KYB-verified supplier member can manage products';
  end if;
  return new;
end;
$$;

create trigger products_guard before insert or update on public.products
for each row execute function private.guard_product_owner();

create function private.guard_rfq_quote()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and (
    new.rfq_id is distinct from old.rfq_id
    or new.supplier_org_id is distinct from old.supplier_org_id
  ) then
    raise exception 'Quote ownership cannot be changed';
  end if;
  if not private.is_verified_supplier(new.supplier_org_id) then
    raise exception 'Only a KYB-verified supplier member can submit quotes';
  end if;
  if not exists (
    select 1 from public.rfqs r
    where r.id = new.rfq_id and r.status = 'open'
      and r.buyer_org_id <> new.supplier_org_id
  ) then
    raise exception 'Quotes can only be submitted to open RFQs';
  end if;
  return new;
end;
$$;

create trigger rfq_quotes_guard before insert or update on public.rfq_quotes
for each row execute function private.guard_rfq_quote();

create function private.guard_rfq()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.is_verified_buyer_org(new.buyer_org_id) then
    raise exception 'A KYB-verified buyer member is required to create an RFQ';
  end if;
  if tg_op = 'INSERT' then
    new.created_by := (select auth.uid());
    new.status := 'open';
  elsif new.buyer_org_id is distinct from old.buyer_org_id
    or new.created_by is distinct from old.created_by then
    raise exception 'RFQ ownership cannot be changed';
  end if;
  return new;
end;
$$;

create trigger rfqs_guard before insert or update on public.rfqs
for each row execute function private.guard_rfq();

create function private.guard_order()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_offer public.offers%rowtype;
  v_product public.products%rowtype;
begin
  if tg_op = 'INSERT' then
    if not private.is_verified_buyer_org(new.buyer_org_id) then
      raise exception 'A KYB-verified buyer member is required to request an order';
    end if;
    select o.* into v_offer
    from public.offers o
    join public.products p on p.id = o.product_id
    join public.organizations s on s.id = o.supplier_org_id
    where o.id = new.offer_id and o.status = 'active'
      and p.status = 'published' and s.kyb_status = 'verified';
    if not found or new.buyer_org_id = v_offer.supplier_org_id then
      raise exception 'Selected offer is unavailable';
    end if;
    select p.* into v_product
    from public.products p
    where p.id = v_offer.product_id;
    if new.quantity < v_offer.minimum_order_quantity then
      raise exception 'Order quantity is below the offer minimum';
    end if;
    new.supplier_org_id := v_offer.supplier_org_id;
    new.product_name_snapshot := v_product.name;
    new.cas_number_snapshot := v_product.cas_number;
    new.unit_price := v_offer.price;
    new.currency := v_offer.currency;
    new.status := 'requested';
    new.created_by := (select auth.uid());
    return new;
  end if;

  if new.buyer_org_id is distinct from old.buyer_org_id
    or new.supplier_org_id is distinct from old.supplier_org_id
    or new.offer_id is distinct from old.offer_id
    or new.product_name_snapshot is distinct from old.product_name_snapshot
    or new.cas_number_snapshot is distinct from old.cas_number_snapshot
    or new.quantity is distinct from old.quantity
    or new.unit_price is distinct from old.unit_price
    or new.currency is distinct from old.currency
    or new.created_by is distinct from old.created_by then
    raise exception 'Order terms cannot be changed after submission';
  end if;
  if new.supplier_note is distinct from old.supplier_note
    and not private.is_verified_supplier(old.supplier_org_id) then
    raise exception 'Only a KYB-verified supplier can change its order note';
  end if;
  if new.status is not distinct from old.status then
    return new;
  end if;

  if new.status = 'cancelled' then
    if old.status = 'requested' and private.is_verified_buyer_org(old.buyer_org_id) then
      return new;
    elsif old.status in ('accepted', 'processing') and private.is_verified_supplier(old.supplier_org_id) then
      return new;
    end if;
  elsif new.status in ('accepted', 'rejected') and old.status = 'requested'
    and private.is_verified_supplier(old.supplier_org_id) then
    return new;
  elsif new.status = 'processing' and old.status = 'accepted'
    and private.is_verified_supplier(old.supplier_org_id) then
    return new;
  elsif new.status = 'shipped' and old.status = 'processing'
    and private.is_verified_supplier(old.supplier_org_id) then
    return new;
  elsif new.status = 'completed' and old.status = 'shipped'
    and private.is_verified_buyer_org(old.buyer_org_id) then
    return new;
  end if;

  raise exception 'Invalid order status transition or unauthorized actor';
end;
$$;

create trigger orders_guard before insert or update on public.orders
for each row execute function private.guard_order();

create function private.guard_sample_request()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if not private.is_verified_buyer_org(new.buyer_org_id) then
      raise exception 'A KYB-verified buyer member is required to request a sample';
    end if;
    if not exists (
      select 1 from public.products p
      join public.organizations s on s.id = p.supplier_org_id
      where p.id = new.product_id and p.supplier_org_id = new.supplier_org_id
        and p.status = 'published' and s.kyb_status = 'verified'
        and new.buyer_org_id <> p.supplier_org_id
    ) then
      raise exception 'Selected product is unavailable';
    end if;
    new.product_name_snapshot := (
      select p.name from public.products p where p.id = new.product_id
    );
    new.created_by := (select auth.uid());
    new.status := 'requested';
    return new;
  end if;

  if new.buyer_org_id is distinct from old.buyer_org_id
    or new.supplier_org_id is distinct from old.supplier_org_id
    or new.product_id is distinct from old.product_id
    or new.product_name_snapshot is distinct from old.product_name_snapshot
    or new.created_by is distinct from old.created_by then
    raise exception 'Sample request identity cannot be changed';
  end if;
  if new.supplier_note is distinct from old.supplier_note
    and not private.is_verified_supplier(old.supplier_org_id) then
    raise exception 'Only the verified supplier may update the supplier note';
  end if;
  if new.status is distinct from old.status then
    if old.status = 'requested' and new.status = 'cancelled'
      and private.is_verified_buyer_org(old.buyer_org_id) then
      return new;
    end if;
    if old.status = 'shipped' and new.status = 'completed'
      and private.is_verified_buyer_org(old.buyer_org_id) then
      return new;
    end if;
    if private.is_verified_supplier(old.supplier_org_id) and (
      (old.status = 'requested' and new.status in ('accepted', 'rejected', 'cancelled'))
      or (old.status = 'accepted' and new.status in ('shipped', 'cancelled'))
      or (old.status = 'shipped' and new.status = 'completed')
    ) then
      return new;
    end if;
    raise exception 'Invalid sample status transition or unauthorized actor';
  end if;
  return new;
end;
$$;

create trigger sample_requests_guard before insert or update on public.sample_requests
for each row execute function private.guard_sample_request();

create function private.guard_pool_participant()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform 1
  from public.group_buy_pools
  where id = new.pool_id
  for update;

  if not private.is_verified_buyer_org(new.buyer_org_id)
    or not exists (
      select 1
      from public.group_buy_pools pool
      join public.products product on product.id = pool.product_id
      join public.organizations supplier on supplier.id = product.supplier_org_id
      where pool.id = new.pool_id
        and pool.status = 'collecting'
        and product.status = 'published'
        and supplier.kyb_status = 'verified'
        and coalesce((
          select sum(existing.quantity)
          from public.pool_participants existing
          where existing.pool_id = new.pool_id
            and existing.id <> new.id
        ), 0) + new.quantity <= pool.target_quantity
    ) then
    raise exception 'Pool participation is not permitted';
  end if;
  if tg_op = 'INSERT' then
    new.created_by := (select auth.uid());
  elsif new.pool_id is distinct from old.pool_id
    or new.buyer_org_id is distinct from old.buyer_org_id
    or new.created_by is distinct from old.created_by then
    raise exception 'Pool participant ownership cannot be changed';
  end if;
  return new;
end;
$$;

create trigger pool_participants_guard before insert or update on public.pool_participants
for each row execute function private.guard_pool_participant();

create function public.join_group_buy_pool(
  p_product_id uuid,
  p_quantity numeric,
  p_target_quantity numeric default 25,
  p_quantity_unit text default 'kg',
  p_note text default null
)
returns table(pool_id uuid, participant_id uuid, total_quantity numeric)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_buyer_org_id uuid;
  v_pool public.group_buy_pools%rowtype;
  v_participant public.pool_participants%rowtype;
  v_total numeric(18, 4);
begin
  if (select auth.uid()) is null
    or p_quantity is null or p_quantity <= 0
    or p_target_quantity is null or p_target_quantity <= 0
    or length(trim(coalesce(p_quantity_unit, ''))) not between 1 and 32
    or length(coalesce(p_note, '')) > 2000 then
    raise exception 'Invalid pool contribution';
  end if;

  select m.organization_id into v_buyer_org_id
  from public.memberships m
  join public.organizations o on o.id = m.organization_id
  where m.user_id = (select auth.uid())
    and m.role = 'buyer'
    and o.kyb_status = 'verified'
  order by m.created_at
  limit 1;
  if not found then
    raise exception 'A KYB-verified buyer membership is required';
  end if;

  if not exists (
    select 1
    from public.products p
    join public.organizations s on s.id = p.supplier_org_id
    where p.id = p_product_id
      and p.status = 'published'
      and s.kyb_status = 'verified'
      and p.supplier_org_id <> v_buyer_org_id
  ) then
    raise exception 'Product is unavailable for group-buy participation';
  end if;

  select pool.* into v_pool
  from public.group_buy_pools pool
  where pool.product_id = p_product_id and pool.status = 'collecting'
  for update;
  if not found then
    begin
      insert into public.group_buy_pools (
        buyer_org_id, product_id, target_quantity, quantity_unit, created_by
      )
      values (
        v_buyer_org_id, p_product_id, p_target_quantity, p_quantity_unit, (select auth.uid())
      )
      returning * into v_pool;
    exception when unique_violation then
      select pool.* into v_pool
      from public.group_buy_pools pool
      where pool.product_id = p_product_id and pool.status = 'collecting'
      for update;
    end;
  end if;
  if v_pool.id is null then
    raise exception 'Could not create or locate an open pool';
  end if;

  select participant.* into v_participant
  from public.pool_participants participant
  where participant.pool_id = v_pool.id
    and participant.buyer_org_id = v_buyer_org_id
  for update;
  if found then
    update public.pool_participants
    set quantity = v_participant.quantity + p_quantity,
        note = coalesce(nullif(trim(p_note), ''), v_participant.note)
    where id = v_participant.id
    returning * into v_participant;
  else
    insert into public.pool_participants (
      pool_id, buyer_org_id, quantity, note, created_by
    )
    values (
      v_pool.id, v_buyer_org_id, p_quantity, nullif(trim(p_note), ''), (select auth.uid())
    )
    returning * into v_participant;
  end if;

  select coalesce(sum(participant.quantity), 0) into v_total
  from public.pool_participants participant
  where participant.pool_id = v_pool.id;
  return query select v_pool.id, v_participant.id, v_total;
end;
$$;

revoke all on function public.join_group_buy_pool(uuid, numeric, numeric, text, text) from public, anon;
grant execute on function public.join_group_buy_pool(uuid, numeric, numeric, text, text) to authenticated;

create function public.get_group_buy_pool_progress(p_pool_ids uuid[])
returns table(pool_id uuid, total_quantity numeric)
language sql
stable
security definer
set search_path = ''
as $$
  select pool.id, coalesce(sum(participant.quantity), 0)
  from public.group_buy_pools pool
  left join public.pool_participants participant on participant.pool_id = pool.id
  where pool.id = any(coalesce(p_pool_ids, array[]::uuid[]))
    and (
      private.is_org_member(pool.buyer_org_id, 'buyer')
      or private.is_pool_participant(pool.id)
      or exists (
        select 1 from public.products product
        where product.id = pool.product_id
          and private.is_org_member(product.supplier_org_id, 'supplier')
      )
    )
  group by pool.id;
$$;

revoke all on function public.get_group_buy_pool_progress(uuid[]) from public, anon;
grant execute on function public.get_group_buy_pool_progress(uuid[]) to authenticated;

create function private.guard_pool()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if not private.is_verified_buyer_org(new.buyer_org_id)
      or not exists (
        select 1 from public.products p
        join public.organizations s on s.id = p.supplier_org_id
        where p.id = new.product_id and p.status = 'published' and s.kyb_status = 'verified'
          and new.buyer_org_id <> p.supplier_org_id
      ) then
      raise exception 'A verified buyer and published supplier product are required';
    end if;
    new.created_by := (select auth.uid());
    new.status := 'collecting';
  else
    if new.buyer_org_id is distinct from old.buyer_org_id
      or new.product_id is distinct from old.product_id
      or new.created_by is distinct from old.created_by then
      raise exception 'Pool ownership cannot be changed';
    end if;

    if new.status is distinct from old.status then
      if new.status = 'closed'
        and exists (
          select 1
          from public.products p
          where p.id = old.product_id
            and private.is_verified_supplier(p.supplier_org_id)
        )
        and coalesce((
          select sum(pp.quantity)
          from public.pool_participants pp
          where pp.pool_id = old.id
        ), 0) >= old.target_quantity then
        return new;
      elsif new.status = 'cancelled'
        and old.status = 'collecting'
        and private.is_verified_buyer_org(old.buyer_org_id) then
        return new;
      end if;
      raise exception 'Pool status transition is not permitted';
    end if;

    if not private.is_verified_buyer_org(old.buyer_org_id)
      or coalesce((
        select sum(pp.quantity)
        from public.pool_participants pp
        where pp.pool_id = old.id
      ), 0) > new.target_quantity then
      raise exception 'Only the verified buyer can edit a pool target or note';
    end if;
  end if;
  return new;
end;
$$;

create trigger pools_guard before insert or update on public.group_buy_pools
for each row execute function private.guard_pool();

create function private.write_audit_log()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_old jsonb;
  v_new jsonb;
  v_entity_id uuid;
  v_entity_type text := tg_table_name;
  v_action text;
  v_buyer_org_id uuid;
  v_supplier_org_id uuid;
  v_actor_user_id uuid := (select auth.uid());
begin
  if tg_op <> 'INSERT' then v_old := to_jsonb(old); end if;
  if tg_op <> 'DELETE' then v_new := to_jsonb(new); end if;
  if v_actor_user_id is null then
    if tg_table_name = 'organizations' then
      v_actor_user_id := coalesce(
        (v_new ->> 'kyb_reviewed_by')::uuid,
        (v_old ->> 'kyb_reviewed_by')::uuid
      );
    else
      v_actor_user_id := coalesce(
        (v_new ->> 'created_by')::uuid,
        (v_old ->> 'created_by')::uuid
      );
    end if;
  end if;
  v_entity_id := coalesce((v_new ->> 'id')::uuid, (v_old ->> 'id')::uuid);
  v_action := lower(tg_op);

  if tg_table_name = 'orders' or tg_table_name = 'sample_requests' then
    v_buyer_org_id := coalesce((v_new ->> 'buyer_org_id')::uuid, (v_old ->> 'buyer_org_id')::uuid);
    v_supplier_org_id := coalesce((v_new ->> 'supplier_org_id')::uuid, (v_old ->> 'supplier_org_id')::uuid);
    if v_buyer_org_id is not null then
      insert into public.audit_logs (organization_id, actor_user_id, entity_type, entity_id, action, old_data, new_data)
      values (v_buyer_org_id, v_actor_user_id, v_entity_type, v_entity_id, v_action, v_old, v_new);
    end if;
    if v_supplier_org_id is not null and v_supplier_org_id is distinct from v_buyer_org_id then
      insert into public.audit_logs (organization_id, actor_user_id, entity_type, entity_id, action, old_data, new_data)
      values (v_supplier_org_id, v_actor_user_id, v_entity_type, v_entity_id, v_action, v_old, v_new);
    end if;
  else
    v_buyer_org_id := coalesce((v_new ->> 'buyer_org_id')::uuid, (v_old ->> 'buyer_org_id')::uuid);
    v_supplier_org_id := coalesce((v_new ->> 'supplier_org_id')::uuid, (v_old ->> 'supplier_org_id')::uuid);
    if tg_table_name = 'products' then
      v_supplier_org_id := coalesce((v_new ->> 'supplier_org_id')::uuid, (v_old ->> 'supplier_org_id')::uuid);
    elsif tg_table_name = 'offers' then
      v_supplier_org_id := coalesce((v_new ->> 'supplier_org_id')::uuid, (v_old ->> 'supplier_org_id')::uuid);
    elsif tg_table_name = 'group_buy_pools' or tg_table_name = 'rfqs' then
      v_buyer_org_id := coalesce((v_new ->> 'buyer_org_id')::uuid, (v_old ->> 'buyer_org_id')::uuid);
    elsif tg_table_name = 'rfq_quotes' then
      v_supplier_org_id := coalesce((v_new ->> 'supplier_org_id')::uuid, (v_old ->> 'supplier_org_id')::uuid);
    elsif tg_table_name = 'pool_participants' then
      v_buyer_org_id := coalesce((v_new ->> 'buyer_org_id')::uuid, (v_old ->> 'buyer_org_id')::uuid);
    elsif tg_table_name = 'coa_documents' then
      v_supplier_org_id := coalesce((v_new ->> 'supplier_org_id')::uuid, (v_old ->> 'supplier_org_id')::uuid);
    elsif tg_table_name = 'organizations' then
      v_buyer_org_id := coalesce((v_new ->> 'id')::uuid, (v_old ->> 'id')::uuid);
    end if;
    if coalesce(v_supplier_org_id, v_buyer_org_id) is not null then
      insert into public.audit_logs (organization_id, actor_user_id, entity_type, entity_id, action, old_data, new_data)
      values (coalesce(v_supplier_org_id, v_buyer_org_id), v_actor_user_id, v_entity_type, v_entity_id, v_action, v_old, v_new);
    end if;
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

create trigger products_audit after insert or update or delete on public.products
for each row execute function private.write_audit_log();
create trigger offers_audit after insert or update or delete on public.offers
for each row execute function private.write_audit_log();
create trigger pools_audit after insert or update or delete on public.group_buy_pools
for each row execute function private.write_audit_log();
create trigger rfqs_audit after insert or update or delete on public.rfqs
for each row execute function private.write_audit_log();
create trigger rfq_quotes_audit after insert or update or delete on public.rfq_quotes
for each row execute function private.write_audit_log();
create trigger orders_audit after insert or update or delete on public.orders
for each row execute function private.write_audit_log();
create trigger sample_requests_audit after insert or update or delete on public.sample_requests
for each row execute function private.write_audit_log();
create trigger pool_participants_audit after insert or update or delete on public.pool_participants
for each row execute function private.write_audit_log();
create trigger coa_documents_audit after insert or update or delete on public.coa_documents
for each row execute function private.write_audit_log();
create trigger organizations_kyb_audit after update of kyb_status on public.organizations
for each row execute function private.write_audit_log();

create function private.enqueue_transactional_email()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_recipient uuid;
  v_template text;
  v_payload jsonb;
  v_recipient_org uuid;
  v_recipient_role text;
begin
  if tg_table_name = 'orders' and tg_op = 'INSERT' then
    v_template := 'order_created';
    v_recipient_org := new.supplier_org_id;
    v_recipient_role := 'supplier';
    v_payload := jsonb_build_object('order_id', new.id, 'status', new.status);
  elsif tg_table_name = 'orders' and tg_op = 'UPDATE' and new.status is distinct from old.status then
    v_template := 'order_status_changed';
    v_recipient_org := new.buyer_org_id;
    v_recipient_role := 'buyer';
    v_payload := jsonb_build_object('order_id', new.id, 'status', new.status);
  elsif tg_table_name = 'sample_requests' and tg_op = 'INSERT' then
    v_template := 'sample_request_created';
    v_recipient_org := new.supplier_org_id;
    v_recipient_role := 'supplier';
    v_payload := jsonb_build_object('sample_request_id', new.id);
  elsif tg_table_name = 'rfqs' and tg_op = 'INSERT' then
    v_template := 'rfq_created';
    v_payload := jsonb_build_object('rfq_id', new.id, 'title', new.title);
    for v_recipient in
      select m.user_id
      from public.memberships m
      join public.organizations o on o.id = m.organization_id
      where m.role = 'supplier' and o.kyb_status = 'verified'
    loop
      insert into public.email_outbox(recipient_user_id, template, payload)
      values (v_recipient, v_template, v_payload);
    end loop;
    return new;
  elsif tg_table_name = 'rfq_quotes' and tg_op = 'INSERT' then
    v_template := 'rfq_quote_created';
    select r.buyer_org_id into v_recipient_org
    from public.rfqs r
    where r.id = new.rfq_id;
    v_recipient_role := 'buyer';
    v_payload := jsonb_build_object('rfq_id', new.rfq_id, 'quote_id', new.id);
  elsif tg_table_name = 'pool_participants' and tg_op = 'INSERT' then
    v_template := 'pool_participant_created';
    v_payload := jsonb_build_object('pool_id', new.pool_id, 'quantity', new.quantity);
    for v_recipient in
      select distinct m.user_id
      from public.memberships m
      join public.organizations o on o.id = m.organization_id
      where o.kyb_status = 'verified'
        and (
          m.organization_id in (
            select pool.buyer_org_id
            from public.group_buy_pools pool
            where pool.id = new.pool_id
            union
            select product.supplier_org_id
            from public.group_buy_pools pool
            join public.products product on product.id = pool.product_id
            where pool.id = new.pool_id
            union
            select participant.buyer_org_id
            from public.pool_participants participant
            where participant.pool_id = new.pool_id
          )
        )
    loop
      insert into public.email_outbox(recipient_user_id, template, payload)
      values (v_recipient, v_template, v_payload);
    end loop;
    return new;
  elsif tg_table_name = 'group_buy_pools'
    and tg_op = 'UPDATE'
    and new.status is distinct from old.status then
    v_template := 'pool_status_changed';
    v_payload := jsonb_build_object('pool_id', new.id, 'status', new.status);
    for v_recipient in
      select distinct m.user_id
      from public.memberships m
      join public.organizations o on o.id = m.organization_id
      where o.kyb_status = 'verified'
        and m.organization_id in (
          select pool.buyer_org_id
          from public.group_buy_pools pool
          where pool.id = new.id
          union
          select product.supplier_org_id
          from public.group_buy_pools pool
          join public.products product on product.id = pool.product_id
          where pool.id = new.id
          union
          select participant.buyer_org_id
          from public.pool_participants participant
          where participant.pool_id = new.id
        )
    loop
      insert into public.email_outbox(recipient_user_id, template, payload)
      values (v_recipient, v_template, v_payload);
    end loop;
    return new;
  else
    return new;
  end if;

  for v_recipient in
    select m.user_id
    from public.memberships m
    join public.organizations o on o.id = m.organization_id
    where m.organization_id = v_recipient_org
      and m.role = v_recipient_role
      and o.kyb_status = 'verified'
  loop
    insert into public.email_outbox(recipient_user_id, template, payload)
    values (v_recipient, v_template, v_payload);
  end loop;
  return new;
end;
$$;

create trigger orders_email_outbox after insert or update on public.orders
for each row execute function private.enqueue_transactional_email();
create trigger samples_email_outbox after insert on public.sample_requests
for each row execute function private.enqueue_transactional_email();
create trigger rfqs_email_outbox after insert on public.rfqs
for each row execute function private.enqueue_transactional_email();
create trigger rfq_quotes_email_outbox after insert on public.rfq_quotes
for each row execute function private.enqueue_transactional_email();
create trigger pools_email_outbox after update on public.group_buy_pools
for each row execute function private.enqueue_transactional_email();
create trigger pool_participants_email_outbox after insert on public.pool_participants
for each row execute function private.enqueue_transactional_email();

create function public.claim_email_outbox(p_limit integer default 20)
returns setof public.email_outbox
language sql
security definer
set search_path = ''
as $$
  with candidates as (
    select e.id
    from public.email_outbox e
    where (
      (e.status in ('pending', 'failed') and e.next_attempt_at <= now() and e.attempts < 5)
      or (e.status = 'processing' and e.locked_at < now() - interval '15 minutes')
    )
    order by e.created_at
    for update skip locked
    limit greatest(1, least(coalesce(p_limit, 20), 100))
  )
  update public.email_outbox e
  set status = 'processing', attempts = e.attempts + 1, locked_at = now(), last_error = null
  from candidates c
  where e.id = c.id
  returning e.*;
$$;

revoke all on function public.claim_email_outbox(integer) from public, anon, authenticated;
grant execute on function public.claim_email_outbox(integer) to service_role;

alter table public.organizations enable row level security;
alter table public.profiles enable row level security;
alter table public.memberships enable row level security;
alter table public.products enable row level security;
alter table public.offers enable row level security;
alter table public.group_buy_pools enable row level security;
alter table public.pool_participants enable row level security;
alter table public.rfqs enable row level security;
alter table public.rfq_quotes enable row level security;
alter table public.orders enable row level security;
alter table public.sample_requests enable row level security;
alter table public.coa_documents enable row level security;
alter table public.audit_logs enable row level security;
alter table public.email_outbox enable row level security;

create policy organizations_read_member on public.organizations
for select to authenticated using (private.is_org_member(id));
create policy organizations_create_self on public.organizations
for insert to authenticated with check (created_by = (select auth.uid()));

create policy profiles_read_self on public.profiles
for select to authenticated using (user_id = (select auth.uid()));
create policy profiles_update_self on public.profiles
for update to authenticated using (user_id = (select auth.uid()))
with check (user_id = (select auth.uid()));

create policy memberships_read_org on public.memberships
for select to authenticated using (
  user_id = (select auth.uid()) or private.is_org_member(organization_id)
);
create policy memberships_join_created_org on public.memberships
for insert to authenticated with check (
  user_id = (select auth.uid()) and private.is_org_creator(organization_id)
);

create policy products_read_catalog_or_owner on public.products
for select to anon, authenticated using (
  (
    status = 'published'
    and private.organization_is_verified(supplier_org_id)
  )
  or private.is_org_member(supplier_org_id, 'supplier')
);
create policy products_create_verified_supplier on public.products
for insert to authenticated with check (private.is_verified_supplier(supplier_org_id));
create policy products_update_verified_supplier on public.products
for update to authenticated using (private.is_verified_supplier(supplier_org_id))
with check (private.is_verified_supplier(supplier_org_id));

create policy offers_read_priced on public.offers
for select to authenticated using (
  private.is_org_member(supplier_org_id, 'supplier')
  or (
    status = 'active'
    and private.is_verified_buyer()
    and exists (
      select 1
      from public.products p
      where p.id = product_id and p.status = 'published'
        and private.organization_is_verified(p.supplier_org_id)
    )
  )
);
create policy offers_create_verified_supplier on public.offers
for insert to authenticated with check (private.is_verified_supplier(supplier_org_id));
create policy offers_update_verified_supplier on public.offers
for update to authenticated using (private.is_verified_supplier(supplier_org_id))
with check (private.is_verified_supplier(supplier_org_id));

create policy pools_read_participant_or_supplier on public.group_buy_pools
for select to authenticated using (
  private.is_org_member(buyer_org_id, 'buyer')
  or private.is_pool_participant(id)
  or exists (
    select 1 from public.products p
    where p.id = product_id and private.is_org_member(p.supplier_org_id, 'supplier')
  )
);
create policy pools_create_verified_buyer on public.group_buy_pools
for insert to authenticated with check (
  private.is_verified_buyer_org(buyer_org_id)
  and private.is_org_member(buyer_org_id, 'buyer')
  and created_by = (select auth.uid())
);
create policy pools_update_owner on public.group_buy_pools
for update to authenticated using (
  private.is_verified_buyer_org(buyer_org_id)
  or exists (
    select 1 from public.products p
    where p.id = product_id and private.is_verified_supplier(p.supplier_org_id)
  )
)
with check (
  private.is_verified_buyer_org(buyer_org_id)
  or exists (
    select 1 from public.products p
    where p.id = product_id and private.is_verified_supplier(p.supplier_org_id)
  )
);

create policy pool_participants_read_related on public.pool_participants
for select to authenticated using (
  private.is_org_member(buyer_org_id, 'buyer')
  or exists (
    select 1 from public.group_buy_pools p
    join public.products pr on pr.id = p.product_id
    where p.id = pool_id and private.is_org_member(pr.supplier_org_id, 'supplier')
  )
);
create policy pool_participants_create_verified_buyer on public.pool_participants
for insert to authenticated with check (
  private.is_verified_buyer_org(buyer_org_id)
  and private.is_org_member(buyer_org_id, 'buyer')
  and created_by = (select auth.uid())
);

create policy rfqs_read_open_or_owner on public.rfqs
for select to authenticated using (
  (status = 'open' and exists (
    select 1
    from public.memberships m
    join public.organizations o on o.id = m.organization_id
    where m.user_id = (select auth.uid()) and m.role = 'supplier' and o.kyb_status = 'verified'
  ))
  or private.is_org_member(buyer_org_id, 'buyer')
);
create policy rfqs_create_verified_buyer on public.rfqs
for insert to authenticated with check (
  private.is_verified_buyer_org(buyer_org_id)
  and private.is_org_member(buyer_org_id, 'buyer')
  and created_by = (select auth.uid())
);

create policy rfq_quotes_read_related on public.rfq_quotes
for select to authenticated using (
  private.is_org_member(supplier_org_id, 'supplier')
  or (
    private.is_verified_buyer()
    and exists (
      select 1 from public.rfqs r
      where r.id = rfq_id
        and private.is_org_member(r.buyer_org_id, 'buyer')
        and private.is_verified_buyer_org(r.buyer_org_id)
    )
  )
);
create policy rfq_quotes_create_verified_supplier on public.rfq_quotes
for insert to authenticated with check (private.is_verified_supplier(supplier_org_id));
create policy rfq_quotes_update_verified_supplier on public.rfq_quotes
for update to authenticated using (private.is_verified_supplier(supplier_org_id))
with check (private.is_verified_supplier(supplier_org_id));

create policy orders_read_parties on public.orders
for select to authenticated using (
  private.is_org_member(buyer_org_id, 'buyer') or private.is_org_member(supplier_org_id, 'supplier')
);
create policy orders_create_verified_buyer on public.orders
for insert to authenticated with check (
  private.is_verified_buyer_org(buyer_org_id)
  and private.is_org_member(buyer_org_id, 'buyer')
  and created_by = (select auth.uid())
);
create policy orders_update_parties on public.orders
for update to authenticated using (
  private.is_org_member(buyer_org_id, 'buyer') or private.is_org_member(supplier_org_id, 'supplier')
)
with check (
  private.is_org_member(buyer_org_id, 'buyer') or private.is_org_member(supplier_org_id, 'supplier')
);

create policy samples_read_parties on public.sample_requests
for select to authenticated using (
  private.is_org_member(buyer_org_id, 'buyer') or private.is_org_member(supplier_org_id, 'supplier')
);
create policy samples_create_verified_buyer on public.sample_requests
for insert to authenticated with check (
  private.is_verified_buyer_org(buyer_org_id)
  and private.is_org_member(buyer_org_id, 'buyer')
  and created_by = (select auth.uid())
);
create policy samples_update_supplier on public.sample_requests
for update to authenticated using (
  private.is_org_member(supplier_org_id, 'supplier')
  or private.is_org_member(buyer_org_id, 'buyer')
)
with check (
  private.is_org_member(supplier_org_id, 'supplier')
  or private.is_org_member(buyer_org_id, 'buyer')
);

create policy coa_read_owner_or_verified_buyer on public.coa_documents
for select to authenticated using (
  private.is_org_member(supplier_org_id, 'supplier')
  or (
    private.is_verified_buyer()
    and exists (
      select 1 from public.products p
      where p.id = product_id and p.status = 'published'
        and private.organization_is_verified(p.supplier_org_id)
        and p.supplier_org_id = public.coa_documents.supplier_org_id
    )
  )
);

create policy audit_read_member on public.audit_logs
for select to authenticated using (private.is_org_member(organization_id));

grant select on public.organizations to authenticated;
grant insert (name, tax_id, address, created_by) on public.organizations to authenticated;
grant select on public.profiles to authenticated;
grant update (full_name, phone) on public.profiles to authenticated;
grant select, insert on public.memberships to authenticated;
grant select on public.products to anon, authenticated;
grant insert, update on public.products to authenticated;
grant select, insert, update on public.offers to authenticated;
grant select, insert, update on public.group_buy_pools to authenticated;
grant select, insert on public.pool_participants to authenticated;
grant select, insert on public.rfqs to authenticated;
grant select, insert, update on public.rfq_quotes to authenticated;
grant select, insert, update on public.orders to authenticated;
grant select, insert, update on public.sample_requests to authenticated;
grant select on public.coa_documents to authenticated;
grant select on public.audit_logs to authenticated;
grant all on public.coa_documents, public.audit_logs, public.email_outbox to service_role;
grant usage, select on sequence public.audit_logs_id_seq, public.email_outbox_id_seq to service_role;

revoke update on public.organizations from authenticated;
revoke update, delete on public.memberships from authenticated;
revoke update on public.products from authenticated;
grant update (name, cas_number, description, specifications, status) on public.products to authenticated;
revoke update on public.offers from authenticated;
grant update (price, currency, minimum_order_quantity, quantity_unit, lead_time_days, terms, status) on public.offers to authenticated;
revoke update on public.rfq_quotes from authenticated;
grant update (price, currency, minimum_order_quantity, lead_time_days, terms, status) on public.rfq_quotes to authenticated;
revoke delete on public.products, public.offers, public.orders, public.sample_requests from authenticated;
revoke update on public.orders from authenticated;
grant update (status, supplier_note) on public.orders to authenticated;
revoke update on public.sample_requests from authenticated;
grant update (status, supplier_note) on public.sample_requests to authenticated;
revoke update on public.group_buy_pools from authenticated;
grant update (target_quantity, expires_at, note, status) on public.group_buy_pools to authenticated;
revoke update on public.pool_participants from authenticated;
revoke insert, update, delete on public.coa_documents, public.audit_logs, public.email_outbox from authenticated;
revoke all on public.email_outbox from anon, authenticated;

grant all on all tables in schema public to service_role;
grant usage, select on all sequences in schema public to service_role;
