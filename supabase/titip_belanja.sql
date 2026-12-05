-- SigerLoka: Titip Belanja
-- Jalankan sekali di Supabase SQL Editor. Fitur ini terpisah dari orders reguler.

create table if not exists public.titip_belanja_requests (
  id uuid primary key default gen_random_uuid(),
  request_number text not null unique,
  customer_id uuid not null references auth.users(id) on delete cascade,
  driver_id uuid references auth.users(id) on delete set null,
  store_name text not null,
  store_address text not null,
  store_latitude double precision not null,
  store_longitude double precision not null,
  delivery_address text not null,
  delivery_latitude double precision not null,
  delivery_longitude double precision not null,
  distance_km numeric(10,3) not null,
  items jsonb not null,
  estimated_subtotal integer not null,
  actual_items jsonb,
  actual_subtotal integer,
  delivery_fee integer not null,
  service_fee integer not null default 1000,
  driver_receipt_url text,
  driver_note text,
  grand_total integer,
  status text not null default 'waiting_driver'
    check (status in ('waiting_driver','shopping','waiting_customer_approval','approved','completed','cancelled')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint titip_store_lat_chk check (store_latitude between -90 and 90),
  constraint titip_store_lon_chk check (store_longitude between -180 and 180),
  constraint titip_delivery_lat_chk check (delivery_latitude between -90 and 90),
  constraint titip_delivery_lon_chk check (delivery_longitude between -180 and 180),
  constraint titip_distance_chk check (distance_km > 0),
  constraint titip_estimate_chk check (estimated_subtotal >= 0),
  constraint titip_actual_chk check (actual_subtotal is null or actual_subtotal >= 0)
);

create index if not exists titip_requests_customer_idx
  on public.titip_belanja_requests(customer_id, created_at desc);
create index if not exists titip_requests_driver_idx
  on public.titip_belanja_requests(driver_id, status, created_at desc);
create index if not exists titip_requests_open_idx
  on public.titip_belanja_requests(status, created_at)
  where status = 'waiting_driver';

alter table public.titip_belanja_requests enable row level security;

drop policy if exists "titip customer reads own requests" on public.titip_belanja_requests;
create policy "titip customer reads own requests"
on public.titip_belanja_requests for select to authenticated
using (customer_id = auth.uid());

drop policy if exists "titip assigned driver reads request" on public.titip_belanja_requests;
create policy "titip assigned driver reads request"
on public.titip_belanja_requests for select to authenticated
using (driver_id = auth.uid());

-- Daftar permintaan terbuka hanya dibaca melalui fungsi RPC di tahap integrasi UI.
revoke all on public.titip_belanja_requests from anon, authenticated;
grant select on public.titip_belanja_requests to authenticated;

create or replace function public.create_titip_belanja_request(
  p_store_name text,
  p_store_address text,
  p_store_latitude double precision,
  p_store_longitude double precision,
  p_delivery_address text,
  p_delivery_latitude double precision,
  p_delivery_longitude double precision,
  p_distance_km numeric,
  p_items jsonb,
  p_estimated_subtotal integer
)
returns table(request_id uuid, request_number text, delivery_fee integer, service_fee integer, grand_total_estimate integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_customer uuid := auth.uid();
  v_fee integer;
  v_id uuid := gen_random_uuid();
  v_number text;
  v_line record;
  v_sum integer := 0;
begin
  if v_customer is null then raise exception 'Silakan login terlebih dahulu'; end if;
  if not exists (select 1 from public.profiles p where p.id = v_customer and p.role = 'customer') then
    raise exception 'Fitur Titip Belanja hanya untuk akun pembeli';
  end if;
  if coalesce(trim(p_store_name),'') = '' or coalesce(trim(p_store_address),'') = ''
     or coalesce(trim(p_delivery_address),'') = '' then
    raise exception 'Nama toko dan alamat wajib diisi';
  end if;
  if p_store_latitude not between -90 and 90 or p_store_longitude not between -180 and 180
     or p_delivery_latitude not between -90 and 90 or p_delivery_longitude not between -180 and 180 then
    raise exception 'Titik lokasi toko atau tujuan tidak valid';
  end if;
  if p_distance_km is null or p_distance_km <= 0 then raise exception 'Jarak rute tidak valid'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'Daftar barang masih kosong';
  end if;
  for v_line in
    select x.name, x.quantity, x.estimated_price
    from jsonb_to_recordset(p_items) as x(name text, quantity integer, estimated_price integer)
  loop
    if coalesce(trim(v_line.name),'') = '' or v_line.quantity is null or v_line.quantity <= 0
       or v_line.estimated_price is null or v_line.estimated_price < 0 then
      raise exception 'Data barang, jumlah, atau perkiraan harga tidak valid';
    end if;
    v_sum := v_sum + (v_line.quantity * v_line.estimated_price);
  end loop;
  if v_sum <> p_estimated_subtotal then raise exception 'Subtotal perkiraan tidak sesuai daftar barang'; end if;

  select t.fee into v_fee
  from public.delivery_tariffs t
  where p_distance_km >= t.min_km
    and (t.max_km is null or p_distance_km < t.max_km)
  order by t.min_km desc limit 1;
  if v_fee is null then raise exception 'Tarif pengantaran tidak ditemukan untuk jarak ini'; end if;

  v_number := 'TB' || to_char(now(),'YYMMDD') || upper(substr(replace(v_id::text,'-',''),1,8));
  insert into public.titip_belanja_requests(
    id, request_number, customer_id, store_name, store_address,
    store_latitude, store_longitude, delivery_address, delivery_latitude,
    delivery_longitude, distance_km, items, estimated_subtotal,
    delivery_fee, service_fee
  ) values (
    v_id, v_number, v_customer, trim(p_store_name), trim(p_store_address),
    p_store_latitude, p_store_longitude, trim(p_delivery_address), p_delivery_latitude,
    p_delivery_longitude, p_distance_km, p_items, v_sum, v_fee, 1000
  );
  return query select v_id, v_number, v_fee, 1000, v_sum + v_fee + 1000;
end;
$$;

create or replace function public.claim_titip_belanja_request(p_request_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare v_driver uuid := auth.uid();
begin
  if v_driver is null then raise exception 'Silakan login terlebih dahulu'; end if;
  if not exists (
    select 1 from public.profiles p join public.drivers d on d.user_id = p.id
    where p.id = v_driver and p.role = 'driver' and d.status = 'approved'
  ) then raise exception 'Akun driver belum disetujui'; end if;
  update public.titip_belanja_requests
  set driver_id = v_driver, status = 'shopping', updated_at = now()
  where id = p_request_id and status = 'waiting_driver' and driver_id is null;
  if not found then raise exception 'Permintaan sudah diambil driver lain atau tidak tersedia'; end if;
  return true;
end;
$$;

create or replace function public.submit_titip_belanja_quote(
  p_request_id uuid,
  p_actual_items jsonb,
  p_actual_subtotal integer,
  p_receipt_url text default null,
  p_driver_note text default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare v_driver uuid := auth.uid(); v_sum integer := 0; v_line record; v_fee integer; v_service integer;
begin
  if v_driver is null then raise exception 'Silakan login terlebih dahulu'; end if;
  if jsonb_typeof(p_actual_items) <> 'array' or jsonb_array_length(p_actual_items) = 0 then
    raise exception 'Rincian belanja aktual wajib diisi';
  end if;
  for v_line in
    select x.name, x.quantity, x.actual_price
    from jsonb_to_recordset(p_actual_items) as x(name text, quantity integer, actual_price integer)
  loop
    if coalesce(trim(v_line.name),'') = '' or v_line.quantity is null or v_line.quantity <= 0
       or v_line.actual_price is null or v_line.actual_price < 0 then
      raise exception 'Rincian harga aktual tidak valid';
    end if;
    v_sum := v_sum + (v_line.quantity * v_line.actual_price);
  end loop;
  if v_sum <> p_actual_subtotal then raise exception 'Subtotal aktual tidak sesuai rincian'; end if;
  update public.titip_belanja_requests
  set actual_items = p_actual_items, actual_subtotal = v_sum,
      driver_receipt_url = nullif(trim(p_receipt_url), ''),
      driver_note = nullif(trim(p_driver_note), ''),
      grand_total = v_sum + delivery_fee + service_fee,
      status = 'waiting_customer_approval', updated_at = now()
  where id = p_request_id and driver_id = v_driver and status = 'shopping'
  returning delivery_fee, service_fee into v_fee, v_service;
  if not found then raise exception 'Permintaan tidak ditemukan atau bukan tugas driver ini'; end if;
  return v_sum + v_fee + v_service;
end;
$$;

create or replace function public.approve_titip_belanja_quote(p_request_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.titip_belanja_requests
  set status = 'approved', updated_at = now()
  where id = p_request_id and customer_id = auth.uid()
    and status = 'waiting_customer_approval' and grand_total is not null;
  if not found then raise exception 'Penawaran tidak tersedia untuk disetujui'; end if;
  return true;
end;
$$;

create or replace function public.list_open_titip_belanja_requests()
returns setof public.titip_belanja_requests
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null or not exists (
    select 1 from public.profiles p join public.drivers d on d.user_id = p.id
    where p.id = auth.uid() and p.role = 'driver' and d.status = 'approved'
  ) then raise exception 'Hanya driver yang sudah disetujui'; end if;
  return query select * from public.titip_belanja_requests
    where status = 'waiting_driver' and driver_id is null order by created_at asc;
end;
$$;

revoke all on function public.create_titip_belanja_request(text,text,double precision,double precision,text,double precision,double precision,numeric,jsonb,integer) from public;
revoke all on function public.claim_titip_belanja_request(uuid) from public;
revoke all on function public.submit_titip_belanja_quote(uuid,jsonb,integer,text,text) from public;
revoke all on function public.approve_titip_belanja_quote(uuid) from public;
revoke all on function public.list_open_titip_belanja_requests() from public;

grant execute on function public.create_titip_belanja_request(text,text,double precision,double precision,text,double precision,double precision,numeric,jsonb,integer) to authenticated;
grant execute on function public.claim_titip_belanja_request(uuid) to authenticated;
grant execute on function public.submit_titip_belanja_quote(uuid,jsonb,integer,text,text) to authenticated;
grant execute on function public.approve_titip_belanja_quote(uuid) to authenticated;
grant execute on function public.list_open_titip_belanja_requests() to authenticated;
