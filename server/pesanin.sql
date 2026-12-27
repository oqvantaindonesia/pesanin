-- PESANIN: pesan dari meja lewat QR. Memakai akun, toko, dan produk CASH Q yang sudah ada.
-- Jalankan sekali di Supabase > SQL Editor, setelah file CASH Q lainnya. Aman dijalankan ulang.
-- Tidak mengubah tabel yang sudah ada, hanya menambah satu index di oq_items.
--
-- Status lunas tidak disimpan di sini. Pesanan dianggap lunas kalau ada transaksi CASH Q
-- yang membawa nomor pesanan itu (data.pm), jadi tetap benar walaupun kasir sempat offline.
begin;

create table if not exists public.pm_toko (
  store_id uuid primary key references public.stores (id) on delete cascade,
  kode     text not null unique check (kode ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  meja     integer not null default 10 check (meja between 1 and 200),
  buka     boolean not null default true,
  cashq    boolean not null default false,   -- true: menu diatur dan dibayar di CASH Q
  dibuat   timestamptz not null default now()
);

create table if not exists public.pm_pesanan (
  id       uuid primary key,
  store_id uuid not null references public.pm_toko (store_id) on delete cascade,
  hari     date not null default (now() at time zone 'Asia/Jakarta')::date,
  nomor    integer not null,
  meja     integer not null,
  nama     text not null default '' check (char_length(nama) <= 40),
  items    jsonb not null,
  sub      numeric not null,
  pajak    numeric not null default 0,
  total    numeric not null,
  tahap    text not null default 'baru' check (tahap in ('baru','siap','selesai','batal')),
  dibuat   timestamptz not null default now(),
  diubah   timestamptz not null default now(),
  unique (store_id, hari, nomor)
);
create index if not exists pm_pesanan_aktif on public.pm_pesanan (store_id, dibuat desc);
create index if not exists oq_items_pm on public.oq_items (store_id, (data ->> 'pm')) where coll = 'history' and data ? 'pm';

-- Tabel hanya bisa dibuka lewat fungsi di bawah.
alter table public.pm_toko enable row level security;
alter table public.pm_pesanan enable row level security;
revoke all on public.pm_toko, public.pm_pesanan from anon, authenticated;

-- ---------- dipakai di dalam ----------
create or replace function public.pm_nama_toko(p_store uuid) returns text
language sql stable security definer set search_path = '' as $$
  select coalesce((select nullif(btrim(i.data ->> 'store'), '') from public.oq_items i
    where i.store_id = p_store and i.coll = 'set' and i.id = 'main' and not i.deleted), 'Toko')
$$;

create or replace function public.pm_lunas(p_store uuid, p_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.oq_items i
    where i.store_id = p_store and i.coll = 'history' and i.data ? 'pm' and i.data ->> 'pm' = p_id::text
      and not i.deleted and coalesce(i.data ->> 'void', 'false') in ('false', '0', ''))
$$;

-- Angka dari data produk. Isi yang bukan angka dianggap kosong.
create or replace function public.pm_angka(p jsonb) returns numeric
language sql immutable set search_path = '' as $$
  select case when jsonb_typeof(p) = 'number' then (p #>> '{}')::numeric end
$$;

create or replace function public.pm_pengelola() returns uuid
language plpgsql stable security definer set search_path = '' as $$
declare s uuid := public.my_store();
begin
  if s is null or public.my_role() not in ('owner', 'manager') then raise exception 'Bagian ini khusus Owner atau Manager.'; end if;
  return s;
end $$;

create or replace function public.pm_baris(o public.pm_pesanan) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', o.id, 'nomor', o.nomor, 'meja', o.meja, 'nama', o.nama, 'items', o.items,
    'sub', o.sub, 'pajak', o.pajak, 'total', o.total, 'tahap', o.tahap, 'dibuat', o.dibuat, 'lunas', public.pm_lunas(o.store_id, o.id))
$$;

-- ---------- pelanggan, tanpa akun ----------
create or replace function public.pm_menu(p_kode text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'nama', public.pm_nama_toko(t.store_id), 'meja', t.meja, 'buka', t.buka, 'cashq', t.cashq,
    'pajak', coalesce((select public.pm_angka(i.data -> 'tax') from public.oq_items i
      where i.store_id = t.store_id and i.coll = 'set' and i.id = 'main' and not i.deleted), 0),
    'menu', coalesce((select jsonb_agg(jsonb_build_object('id', i.id, 'nama', i.data ->> 'name', 'harga', public.pm_angka(i.data -> 'price'),
        'jenis', coalesce(i.data ->> 'cat', ''), 'foto', coalesce(i.data ->> 'img', ''),
        'habis', coalesce(public.pm_angka(i.data -> 'stock') <= 0, false), 'laris', coalesce(l.n, 0)) order by i.id)
      from public.oq_items i
      left join (select e ->> 'id' as id, sum((e ->> 'qty')::numeric) as n from public.pm_pesanan p, jsonb_array_elements(p.items) e
        where p.store_id = t.store_id and p.tahap <> 'batal' and p.dibuat > now() - interval '30 days' group by 1) l on l.id = i.id
      where i.store_id = t.store_id and i.coll = 'products' and not i.deleted
        and public.pm_angka(i.data -> 'price') > 0 and coalesce(i.data ->> 'name', '') <> ''), '[]'::jsonb))
  from public.pm_toko t where t.kode = lower(btrim(p_kode))
$$;

-- Harga selalu diambil dari server. Nomor pesanan (p_id) dibuat HP pelanggan supaya kirim ulang tidak menjadi pesanan ganda.
create or replace function public.pm_pesan(p_id uuid, p_kode text, p_meja integer, p_nama text, p_items jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  t public.pm_toko; o public.pm_pesanan; x record; baris jsonb := '[]'; v_sub numeric := 0; v_pajak numeric; v_nomor integer;
  v_hari date := (now() at time zone 'Asia/Jakarta')::date;
begin
  select * into t from public.pm_toko where kode = lower(btrim(p_kode));
  if t.store_id is null then raise exception 'Toko tidak ditemukan.'; end if;
  if p_id is null then raise exception 'Pesanan tidak lengkap.'; end if;
  perform pg_advisory_xact_lock(hashtextextended(t.store_id::text, 7));
  select * into o from public.pm_pesanan where id = p_id;
  if o.id is not null then
    if o.store_id <> t.store_id then raise exception 'Pesanan tidak lengkap.'; end if;
    return public.pm_baris(o);
  end if;
  if not t.buka then raise exception 'Toko sedang tidak menerima pesanan dari meja.'; end if;
  if p_meja is null or p_meja < 1 or p_meja > t.meja then raise exception 'Nomor meja tidak ada.'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) not between 1 and 40 then raise exception 'Pesanan masih kosong.'; end if;
  if (select count(*) from public.pm_pesanan where store_id = t.store_id and meja = p_meja and dibuat > now() - interval '10 minutes') >= 6
    or (select count(*) from public.pm_pesanan where store_id = t.store_id and dibuat > now() - interval '10 minutes') >= 80 then
    raise exception 'Pesanan terlalu sering. Tunggu sebentar atau pesan di kasir.';
  end if;

  for x in
    select a.id, a.qty, a.catatan, i.data ->> 'name' as nama, public.pm_angka(i.data -> 'price') as harga, public.pm_angka(i.data -> 'stock') as stok
    from (
      select e ->> 'id' as id, sum(coalesce(public.pm_angka(e -> 'qty'), 0)) as qty,
        left(string_agg(nullif(btrim(e ->> 'catatan'), ''), ', '), 100) as catatan, min(u) as urut
      from jsonb_array_elements(p_items) with ordinality r (e, u) group by e ->> 'id'
    ) a
    left join public.oq_items i on i.store_id = t.store_id and i.coll = 'products' and i.id = a.id and not i.deleted
    order by a.urut
  loop
    if x.harga is null or x.harga <= 0 then raise exception 'Ada menu yang sudah tidak dijual. Muat ulang halaman ini.'; end if;
    if x.qty < 1 or x.qty > 99 or x.qty <> trunc(x.qty) then raise exception 'Jumlah pesanan tidak benar.'; end if;
    if x.stok is not null and x.stok < x.qty then
      raise exception '%', case when x.stok <= 0 then x.nama || ' habis.' else x.nama || ' tinggal ' || x.stok || '.' end;
    end if;
    baris := baris || jsonb_build_object('id', x.id, 'nama', x.nama, 'harga', x.harga, 'qty', x.qty, 'catatan', coalesce(x.catatan, ''));
    v_sub := v_sub + x.harga * x.qty;
  end loop;

  select round(v_sub * greatest(0, coalesce(public.pm_angka(i.data -> 'tax'), 0)) / 100) into v_pajak
    from public.oq_items i where i.store_id = t.store_id and i.coll = 'set' and i.id = 'main' and not i.deleted;
  v_pajak := coalesce(v_pajak, 0);
  select coalesce(max(nomor), 0) + 1 into v_nomor from public.pm_pesanan where store_id = t.store_id and hari = v_hari;
  insert into public.pm_pesanan (id, store_id, hari, nomor, meja, nama, items, sub, pajak, total)
  values (p_id, t.store_id, v_hari, v_nomor, p_meja, left(coalesce(btrim(p_nama), ''), 40), baris, v_sub, v_pajak, v_sub + v_pajak)
  returning * into o;
  return public.pm_baris(o);
end $$;

-- Hanya untuk pemegang nomor pesanan (uuid acak yang tersimpan di HP pemesan).
create or replace function public.pm_status(p_ids uuid[]) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(public.pm_baris(o) order by o.dibuat desc), '[]'::jsonb)
  from public.pm_pesanan o where o.id = any (p_ids[1:10]) and o.dibuat > now() - interval '1 day'
$$;

-- ---------- akun toko ----------
-- Toko dan pesanan yang masih berjalan, dalam satu panggilan. Null kalau Pesanin belum diaktifkan.
create or replace function public.pm_saya() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('kode', t.kode, 'meja', t.meja, 'buka', t.buka, 'cashq', t.cashq, 'nama', public.pm_nama_toko(t.store_id),
    'peran', public.my_role(),
    'pesanan', coalesce((select jsonb_agg(public.pm_baris(o) order by o.dibuat) from (
      select * from public.pm_pesanan p where p.store_id = t.store_id and p.dibuat > now() - interval '1 day' and p.tahap in ('baru', 'siap')
      order by p.dibuat desc limit 200) o), '[]'::jsonb))
  from public.pm_toko t where t.store_id = public.my_store()
$$;

-- Angka untuk dashboard: p_hari hari terakhir dan periode sebelumnya. Pendapatan toko CASH Q hanya menghitung pesanan yang sudah lunas.
create or replace function public.pm_laporan(p_hari integer) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  s uuid := public.pm_pengelola(); n integer := least(greatest(coalesce(p_hari, 7), 1), 90);
  ini date := (now() at time zone 'Asia/Jakarta')::date; awal date := ini - (n - 1); r jsonb;
begin
  with h as (
    select distinct i.data ->> 'pm' as pm from public.oq_items i
    where i.store_id = s and i.coll = 'history' and i.data ? 'pm' and not i.deleted and coalesce(i.data ->> 'void', 'false') in ('false', '0', '')
  ), o as (
    select p.hari, p.items, p.total, (not t.cashq or h.pm is not null) as masuk
    from public.pm_pesanan p join public.pm_toko t on t.store_id = p.store_id left join h on h.pm = p.id::text
    where p.store_id = s and p.tahap <> 'batal' and p.hari >= awal - n
  )
  select jsonb_build_object(
    'harian', (select jsonb_agg(jsonb_build_object('hari', d::date, 'n', (select count(*) from o where o.hari = d::date),
      'total', (select coalesce(sum(o.total), 0) from o where o.hari = d::date and o.masuk)) order by d) from generate_series(awal::timestamp, ini::timestamp, interval '1 day') d),
    'lalu', (select jsonb_build_object('n', count(*), 'total', coalesce(sum(total) filter (where masuk), 0)) from o where hari < awal),
    'laris', coalesce((select jsonb_agg(to_jsonb(x)) from (select e ->> 'nama' as nama, sum((e ->> 'qty')::numeric) as qty
      from o, jsonb_array_elements(o.items) e where o.hari >= awal group by 1 order by 2 desc, 1 limit 8) x), '[]'::jsonb)
  ) into r;
  return r;
end $$;

-- Pesanan yang sudah selesai atau dibatalkan, terbaru dulu.
create or replace function public.pm_riwayat() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(public.pm_baris(o) order by o.dibuat desc), '[]'::jsonb) from (
    select * from public.pm_pesanan p where p.store_id = public.my_store() and (p.tahap in ('selesai', 'batal') or p.dibuat <= now() - interval '1 day')
    order by p.dibuat desc limit 100) o
$$;

create or replace function public.pm_aktifkan(p_cashq boolean, p_nama text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s uuid := public.pm_pengelola(); dasar text; pakai_cashq boolean;
begin
  if nullif(btrim(p_nama), '') is not null then
    insert into public.oq_items (store_id, coll, id, data) values (s, 'set', 'main', jsonb_build_object('store', left(btrim(p_nama), 40)))
    on conflict (store_id, coll, id) do update set data = public.oq_items.data || excluded.data, deleted = false;
  end if;
  pakai_cashq := coalesce(p_cashq, false) or exists (select 1 from public.oq_items where store_id = s and coll = 'history');
  dasar := left(coalesce(nullif(btrim(regexp_replace(lower(public.pm_nama_toko(s)), '[^a-z0-9]+', '-', 'g'), '-'), ''), 'toko'), 24);
  for i in 1..20 loop
    begin
      insert into public.pm_toko (store_id, kode, cashq)
      values (s, btrim(dasar, '-') || '-' || chr(97 + floor(random() * 26)::int) || substr(md5(gen_random_uuid()::text), 1, 3), pakai_cashq)
      on conflict (store_id) do update set cashq = public.pm_toko.cashq or excluded.cashq;
      return public.pm_saya();
    exception when unique_violation then null;
    end;
  end loop;
  raise exception 'Belum bisa diaktifkan. Coba lagi.';
end $$;

create or replace function public.pm_atur(p_meja integer, p_buka boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s uuid := public.pm_pengelola();
begin
  update public.pm_toko set meja = coalesce(p_meja, meja), buka = coalesce(p_buka, buka) where store_id = s;
  return public.pm_saya();
end $$;

create or replace function public.pm_tahap(p_id uuid, p_tahap text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update public.pm_pesanan set tahap = p_tahap, diubah = now()
  where id = p_id and store_id = public.my_store() and tahap in ('baru', 'siap');
  if not found then raise exception 'Pesanan ini sudah tidak aktif.'; end if;
end $$;

-- Menu toko yang hanya memakai Pesanin. Disimpan sebagai produk CASH Q, jadi langsung terbawa kalau nanti pakai CASH Q.
create or replace function public.pm_menu_simpan(p_id text, p_nama text, p_harga numeric, p_jenis text, p_foto text, p_habis boolean) returns text
language plpgsql security definer set search_path = '' as $$
declare s uuid := public.pm_pengelola(); v_id text := coalesce(nullif(p_id, ''), 'p' || floor(extract(epoch from clock_timestamp()) * 1000)::bigint); d jsonb;
begin
  if exists (select 1 from public.pm_toko where store_id = s and cashq) then raise exception 'Menu toko ini diatur di CASH Q.'; end if;
  if nullif(btrim(p_nama), '') is null or p_harga is null or p_harga <= 0 or p_harga > 100000000 then raise exception 'Isi nama dan harga menu.'; end if;
  if coalesce(p_foto, '') <> '' and (length(p_foto) > 160000 or p_foto !~ '^data:image/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$') then raise exception 'Foto tidak bisa dipakai.'; end if;
  if nullif(p_id, '') is null and (select count(*) from public.oq_items where store_id = s and coll = 'products' and not deleted) >= 300 then raise exception 'Menu sudah mencapai 300.'; end if;
  d := jsonb_build_object('id', v_id, 'name', left(btrim(p_nama), 60), 'price', round(p_harga), 'cat', left(btrim(coalesce(p_jenis, '')), 30),
    'img', coalesce(p_foto, ''), 'stock', case when p_habis then 0 end);
  insert into public.oq_items (store_id, coll, id, data) values (s, 'products', v_id, jsonb_build_object('cost', 0, 'code', '') || d)
  on conflict (store_id, coll, id) do update set data = public.oq_items.data || d, deleted = false;
  return v_id;
end $$;

create or replace function public.pm_menu_hapus(p_id text) returns void
language plpgsql security definer set search_path = '' as $$
declare s uuid := public.pm_pengelola();
begin
  if exists (select 1 from public.pm_toko where store_id = s and cashq) then raise exception 'Menu toko ini diatur di CASH Q.'; end if;
  update public.oq_items set deleted = true where store_id = s and coll = 'products' and id = p_id;
end $$;

-- ---------- izin ----------
revoke execute on function public.pm_nama_toko(uuid), public.pm_lunas(uuid, uuid), public.pm_angka(jsonb), public.pm_pengelola(), public.pm_baris(public.pm_pesanan),
  public.pm_menu(text), public.pm_pesan(uuid, text, integer, text, jsonb), public.pm_status(uuid[]), public.pm_saya(), public.pm_riwayat(), public.pm_laporan(integer), public.pm_aktifkan(boolean, text),
  public.pm_atur(integer, boolean), public.pm_tahap(uuid, text), public.pm_menu_simpan(text, text, numeric, text, text, boolean), public.pm_menu_hapus(text)
  from public, anon, authenticated;
grant execute on function public.pm_menu(text), public.pm_pesan(uuid, text, integer, text, jsonb), public.pm_status(uuid[]) to anon, authenticated;
grant execute on function public.pm_saya(), public.pm_riwayat(), public.pm_laporan(integer), public.pm_aktifkan(boolean, text), public.pm_atur(integer, boolean), public.pm_tahap(uuid, text),
  public.pm_menu_simpan(text, text, numeric, text, text, boolean), public.pm_menu_hapus(text) to authenticated;

commit;
notify pgrst, 'reload schema';
