-- PESANIN: database sendiri. Semua tabel tertutup, hanya bisa dibuka lewat fungsi di bawah.
create table public.pm_toko (
  id          uuid primary key default gen_random_uuid(),
  kode        text not null unique check (kode ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  nama        text not null check (char_length(btrim(nama)) between 1 and 60),
  meja        integer not null default 10 check (meja between 1 and 200),
  buka        boolean not null default true,
  pajak       numeric not null default 0 check (pajak between 0 and 100),
  cashq_store uuid unique,                     -- toko CASH Q yang tersambung
  bayar_cashq boolean not null default false,  -- true sejak aplikasi CASH Q mulai membaca pesanan meja
  sinkron     timestamptz,
  dibuat      timestamptz not null default now()
);
create table public.pm_akun (
  id       uuid primary key references auth.users (id) on delete cascade,
  toko     uuid not null references public.pm_toko (id) on delete cascade,
  nama     text not null default '',
  peran    text not null default 'kasir' check (peran in ('owner','manager','admin','kasir')),
  aktif    boolean not null default true,
  cashq_id uuid unique,
  dibuat   timestamptz not null default now()
);
create index pm_akun_toko on public.pm_akun (toko);
create table public.pm_menu_item (
  toko   uuid not null references public.pm_toko (id) on delete cascade,
  id     text not null check (char_length(id) between 1 and 60),
  nama   text not null check (char_length(btrim(nama)) between 1 and 80),
  harga  numeric not null check (harga > 0 and harga <= 100000000),
  jenis  text not null default '',
  foto   text not null default '',
  stok   numeric,                              -- null: tidak dihitung
  cashq  boolean not null default false,
  hapus  boolean not null default false,
  diubah timestamptz not null default now(),
  primary key (toko, id)
);
create table public.pm_pesanan (
  id     uuid primary key,
  toko   uuid not null references public.pm_toko (id) on delete cascade,
  hari   date not null default (now() at time zone 'Asia/Jakarta')::date,
  nomor  integer not null,
  meja   integer not null,
  nama   text not null default '' check (char_length(nama) <= 40),
  items  jsonb not null,
  sub    numeric not null,
  pajak  numeric not null default 0,
  total  numeric not null,
  lunas  boolean not null default false,
  tahap  text not null default 'baru' check (tahap in ('baru','siap','selesai','batal')),
  dibuat timestamptz not null default now(),
  diubah timestamptz not null default now(),
  unique (toko, hari, nomor)
);
create index pm_pesanan_waktu on public.pm_pesanan (toko, dibuat desc);
create table public.pm_batas (kunci text not null, hari date not null, n integer not null default 1, primary key (kunci, hari));

alter table public.pm_toko enable row level security;
alter table public.pm_akun enable row level security;
alter table public.pm_menu_item enable row level security;
alter table public.pm_pesanan enable row level security;
alter table public.pm_batas enable row level security;
revoke all on public.pm_toko, public.pm_akun, public.pm_menu_item, public.pm_pesanan, public.pm_batas from anon, authenticated;

-- ---------- dipakai di dalam ----------
create function public.pm_store() returns uuid language sql stable security definer set search_path = '' as $$
  select toko from public.pm_akun where id = auth.uid() and aktif $$;
create function public.pm_pengelola() returns uuid language plpgsql stable security definer set search_path = '' as $$
declare s uuid;
begin
  select toko into s from public.pm_akun where id = auth.uid() and aktif and peran in ('owner', 'manager');
  if s is null then raise exception 'Bagian ini khusus Owner atau Manager.'; end if;
  return s;
end $$;
create function public.pm_angka(p jsonb) returns numeric language sql immutable set search_path = '' as $$
  select case when jsonb_typeof(p) = 'number' then (p #>> '{}')::numeric end $$;
create function public.pm_baris(o public.pm_pesanan) returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('id', o.id, 'nomor', o.nomor, 'meja', o.meja, 'nama', o.nama, 'items', o.items, 'sub', o.sub,
    'pajak', o.pajak, 'total', o.total, 'tahap', o.tahap, 'dibuat', o.dibuat, 'lunas', o.lunas) $$;
create function public.pm_toko_baru(p_nama text) returns uuid language plpgsql security definer set search_path = '' as $$
declare v uuid; n text := left(coalesce(nullif(btrim(p_nama), ''), 'Toko'), 60); d text;
begin
  d := btrim(left(coalesce(nullif(btrim(regexp_replace(lower(n), '[^a-z0-9]+', '-', 'g'), '-'), ''), 'toko'), 24), '-');
  for i in 1..20 loop
    insert into public.pm_toko (nama, kode) values (n, d || '-' || chr(97 + floor(random() * 26)::int) || substr(md5(gen_random_uuid()::text), 1, 3))
    on conflict (kode) do nothing returning id into v;
    if v is not null then return v; end if;
  end loop;
  raise exception 'Toko belum bisa dibuat. Coba lagi.';
end $$;

-- ---------- pelanggan, tanpa akun ----------
create function public.pm_menu(p_kode text) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('nama', t.nama, 'meja', t.meja, 'buka', t.buka, 'cashq', t.bayar_cashq, 'pajak', t.pajak,
    'menu', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'nama', m.nama, 'harga', m.harga, 'jenis', m.jenis, 'foto', m.foto, 'cashq', m.cashq,
        'habis', coalesce(m.stok <= 0, false), 'laris', coalesce(l.n, 0)) order by m.id)
      from public.pm_menu_item m
      left join (select e ->> 'id' as id, sum((e ->> 'qty')::numeric) as n from public.pm_pesanan p, jsonb_array_elements(p.items) e
        where p.toko = t.id and p.tahap <> 'batal' and p.dibuat > now() - interval '30 days' group by 1) l on l.id = m.id
      where m.toko = t.id and not m.hapus), '[]'::jsonb))
  from public.pm_toko t where t.kode = lower(btrim(p_kode)) $$;

-- Harga selalu diambil dari server. Nomor pesanan (p_id) dibuat HP pelanggan supaya kirim ulang tidak menjadi pesanan ganda.
create function public.pm_pesan(p_id uuid, p_kode text, p_meja integer, p_nama text, p_items jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  t public.pm_toko; o public.pm_pesanan; x record; baris jsonb := '[]'; v_sub numeric := 0; v_pajak numeric; v_nomor integer;
  v_hari date := (now() at time zone 'Asia/Jakarta')::date;
begin
  select * into t from public.pm_toko where kode = lower(btrim(p_kode));
  if t.id is null then raise exception 'Toko tidak ditemukan.'; end if;
  if p_id is null then raise exception 'Pesanan tidak lengkap.'; end if;
  perform pg_advisory_xact_lock(hashtextextended(t.id::text, 7));
  select * into o from public.pm_pesanan where id = p_id;
  if o.id is not null then
    if o.toko <> t.id then raise exception 'Pesanan tidak lengkap.'; end if;
    return public.pm_baris(o);
  end if;
  if not t.buka then raise exception 'Toko sedang tidak menerima pesanan dari meja.'; end if;
  if p_meja is null or p_meja < 1 or p_meja > t.meja then raise exception 'Nomor meja tidak ada.'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) not between 1 and 40 then raise exception 'Pesanan masih kosong.'; end if;
  if (select count(*) from public.pm_pesanan where toko = t.id and meja = p_meja and dibuat > now() - interval '10 minutes') >= 6
    or (select count(*) from public.pm_pesanan where toko = t.id and dibuat > now() - interval '10 minutes') >= 80 then
    raise exception 'Pesanan terlalu sering. Tunggu sebentar atau pesan di kasir.';
  end if;
  for x in
    select a.id, a.qty, a.catatan, m.nama, m.harga, m.stok
    from (select e ->> 'id' as id, sum(coalesce(public.pm_angka(e -> 'qty'), 0)) as qty,
        left(string_agg(nullif(btrim(e ->> 'catatan'), ''), ', '), 100) as catatan, min(u) as urut
      from jsonb_array_elements(p_items) with ordinality r (e, u) group by e ->> 'id') a
    left join public.pm_menu_item m on m.toko = t.id and m.id = a.id and not m.hapus
    order by a.urut
  loop
    if x.harga is null then raise exception 'Ada menu yang sudah tidak dijual. Muat ulang halaman ini.'; end if;
    if x.qty < 1 or x.qty > 99 or x.qty <> trunc(x.qty) then raise exception 'Jumlah pesanan tidak benar.'; end if;
    if x.stok is not null and x.stok < x.qty then
      raise exception '%', case when x.stok <= 0 then x.nama || ' habis.' else x.nama || ' tinggal ' || x.stok || '.' end;
    end if;
    baris := baris || jsonb_build_object('id', x.id, 'nama', x.nama, 'harga', x.harga, 'qty', x.qty, 'catatan', coalesce(x.catatan, ''));
    v_sub := v_sub + x.harga * x.qty;
  end loop;
  v_pajak := round(v_sub * t.pajak / 100);
  select coalesce(max(nomor), 0) + 1 into v_nomor from public.pm_pesanan where toko = t.id and hari = v_hari;
  insert into public.pm_pesanan (id, toko, hari, nomor, meja, nama, items, sub, pajak, total)
  values (p_id, t.id, v_hari, v_nomor, p_meja, left(coalesce(btrim(p_nama), ''), 40), baris, v_sub, v_pajak, v_sub + v_pajak) returning * into o;
  return public.pm_baris(o);
end $$;

-- Hanya untuk pemegang nomor pesanan (uuid acak yang tersimpan di HP pemesan).
create function public.pm_status(p_ids uuid[]) returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(public.pm_baris(o) order by o.dibuat desc), '[]'::jsonb)
  from public.pm_pesanan o where o.id = any (p_ids[1:10]) and o.dibuat > now() - interval '1 day' $$;

-- ---------- akun toko ----------
create function public.pm_ringkas(p_toko uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('kode', t.kode, 'meja', t.meja, 'buka', t.buka, 'cashq', t.bayar_cashq, 'sambung', t.cashq_store is not null, 'nama', t.nama,
    'pesanan', coalesce((select jsonb_agg(public.pm_baris(o) order by o.dibuat) from (
      select * from public.pm_pesanan p where p.toko = t.id and p.dibuat > now() - interval '1 day' and p.tahap in ('baru', 'siap')
      order by p.dibuat desc limit 200) o), '[]'::jsonb))
  from public.pm_toko t where t.id = p_toko $$;
create function public.pm_saya() returns jsonb language sql stable security definer set search_path = '' as $$
  select public.pm_ringkas(a.toko) || jsonb_build_object('peran', a.peran) from public.pm_akun a where a.id = auth.uid() and a.aktif $$;
create function public.pm_riwayat() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(public.pm_baris(o) order by o.dibuat desc), '[]'::jsonb) from (
    select * from public.pm_pesanan p where p.toko = public.pm_store() and (p.tahap in ('selesai', 'batal') or p.dibuat <= now() - interval '1 day')
    order by p.dibuat desc limit 100) o $$;
create function public.pm_laporan(p_hari integer) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  s uuid := public.pm_pengelola(); n integer := least(greatest(coalesce(p_hari, 7), 1), 90);
  ini date := (now() at time zone 'Asia/Jakarta')::date; awal date := ini - (n - 1); r jsonb;
begin
  with o as (select p.hari, p.items, p.total, (p.lunas or not t.bayar_cashq) as masuk
    from public.pm_pesanan p join public.pm_toko t on t.id = p.toko where p.toko = s and p.tahap <> 'batal' and p.hari >= awal - n)
  select jsonb_build_object(
    'harian', (select jsonb_agg(jsonb_build_object('hari', d::date, 'n', (select count(*) from o where o.hari = d::date),
      'total', (select coalesce(sum(o.total), 0) from o where o.hari = d::date and o.masuk)) order by d) from generate_series(awal::timestamp, ini::timestamp, interval '1 day') d),
    'lalu', (select jsonb_build_object('n', count(*), 'total', coalesce(sum(total) filter (where masuk), 0)) from o where hari < awal),
    'laris', coalesce((select jsonb_agg(to_jsonb(x)) from (select e ->> 'nama' as nama, sum((e ->> 'qty')::numeric) as qty
      from o, jsonb_array_elements(o.items) e where o.hari >= awal group by 1 order by 2 desc, 1 limit 8) x), '[]'::jsonb)) into r;
  return r;
end $$;
create function public.pm_atur(p_meja integer, p_buka boolean) returns jsonb language plpgsql security definer set search_path = '' as $$
declare s uuid := public.pm_pengelola();
begin
  update public.pm_toko set meja = coalesce(p_meja, meja), buka = coalesce(p_buka, buka) where id = s;
  return public.pm_saya();
end $$;
create function public.pm_tahap(p_id uuid, p_tahap text) returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.pm_pesanan set tahap = p_tahap, diubah = now() where id = p_id and toko = public.pm_store() and tahap in ('baru', 'siap');
  if not found then raise exception 'Pesanan ini sudah tidak aktif.'; end if;
end $$;
create function public.pm_menu_simpan(p_id text, p_nama text, p_harga numeric, p_jenis text, p_foto text, p_habis boolean) returns text
language plpgsql security definer set search_path = '' as $$
declare s uuid := public.pm_pengelola(); v_id text := coalesce(nullif(p_id, ''), 'p' || floor(extract(epoch from clock_timestamp()) * 1000)::bigint);
begin
  if exists (select 1 from public.pm_menu_item where toko = s and id = v_id and cashq) then raise exception 'Menu ini diatur di CASH Q.'; end if;
  if nullif(btrim(p_nama), '') is null or p_harga is null or p_harga <= 0 or p_harga > 100000000 then raise exception 'Isi nama dan harga menu.'; end if;
  if coalesce(p_foto, '') <> '' and (length(p_foto) > 160000 or p_foto !~ '^data:image/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$') then raise exception 'Foto tidak bisa dipakai.'; end if;
  if nullif(p_id, '') is null and (select count(*) from public.pm_menu_item where toko = s and not hapus) >= 300 then raise exception 'Menu sudah mencapai 300.'; end if;
  insert into public.pm_menu_item (toko, id, nama, harga, jenis, foto, stok) values (s, v_id, left(btrim(p_nama), 60), round(p_harga), left(btrim(coalesce(p_jenis, '')), 30), coalesce(p_foto, ''), case when p_habis then 0 end)
  on conflict (toko, id) do update set nama = excluded.nama, harga = excluded.harga, jenis = excluded.jenis, foto = excluded.foto, stok = excluded.stok, hapus = false, diubah = now();
  return v_id;
end $$;
create function public.pm_menu_hapus(p_id text) returns void language plpgsql security definer set search_path = '' as $$
declare s uuid := public.pm_pengelola();
begin
  if exists (select 1 from public.pm_menu_item where toko = s and id = p_id and cashq) then raise exception 'Menu ini diatur di CASH Q.'; end if;
  update public.pm_menu_item set hapus = true, diubah = now() where toko = s and id = p_id;
end $$;

-- ---------- hanya untuk server Pesanin sendiri (service_role) ----------
create function public.pm_cari_akun(p_email text, p_cashq uuid) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('id', u.id, 'email', u.email, 'belum', coalesce(u.raw_app_meta_data ->> 'belum_verifikasi', '') = 'true' or u.email_confirmed_at is null, 'sambung', a.cashq_id is not null and a.cashq_id = p_cashq)
  from auth.users u left join public.pm_akun a on a.id = u.id
  where a.cashq_id = p_cashq or lower(u.email) = lower(p_email) order by (a.cashq_id = p_cashq) desc nulls last limit 1 $$;
create function public.pm_batasi(p_kunci text, p_maks integer) returns boolean language sql security definer set search_path = '' as $$
  insert into public.pm_batas (kunci, hari) values (p_kunci, current_date) on conflict (kunci, hari) do update set n = public.pm_batas.n + 1 returning n <= p_maks $$;
create function public.pm_daftarkan(p_user uuid, p_nama text, p_toko text) returns void language plpgsql security definer set search_path = '' as $$
begin
  insert into public.pm_akun (id, toko, nama, peran) values (p_user, public.pm_toko_baru(p_toko), left(coalesce(btrim(p_nama), ''), 60), 'owner');
end $$;
-- Produk CASH Q disalin apa adanya. Yang sudah dihapus di CASH Q ikut hilang, menu buatan sendiri tetap ada.
create function public.pm_cashq_salin(p_toko uuid, p_nama text, p_pajak numeric, p_produk jsonb) returns integer language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
  update public.pm_toko set nama = left(coalesce(nullif(btrim(p_nama), ''), nama), 60), pajak = least(greatest(coalesce(p_pajak, 0), 0), 100), sinkron = now() where id = p_toko;
  insert into public.pm_menu_item as m (toko, id, nama, harga, jenis, foto, stok, cashq)
  select distinct on (e ->> 'id') p_toko, e ->> 'id', left(btrim(e ->> 'name'), 80), public.pm_angka(e -> 'price'), left(btrim(coalesce(e ->> 'cat', '')), 30),
    case when length(coalesce(e ->> 'img', '')) <= 400000 and e ->> 'img' ~ '^data:image/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$' then e ->> 'img' else '' end, public.pm_angka(e -> 'stock'), true
  from jsonb_array_elements(p_produk) e
  where char_length(coalesce(e ->> 'id', '')) between 1 and 60 and nullif(btrim(e ->> 'name'), '') is not null and public.pm_angka(e -> 'price') > 0 and public.pm_angka(e -> 'price') <= 100000000
  on conflict (toko, id) do update set nama = excluded.nama, harga = excluded.harga, jenis = excluded.jenis, foto = excluded.foto, stok = excluded.stok, cashq = true, hapus = false, diubah = now()
    where (m.nama, m.harga, m.jenis, m.foto, m.stok, m.cashq, m.hapus) is distinct from (excluded.nama, excluded.harga, excluded.jenis, excluded.foto, excluded.stok, true, false);
  update public.pm_menu_item m set hapus = true, diubah = now() where m.toko = p_toko and m.cashq and not m.hapus
    and not exists (select 1 from jsonb_array_elements(p_produk) e where e ->> 'id' = m.id);
  select count(*) into n from public.pm_menu_item where toko = p_toko and cashq and not hapus;
  return n;
end $$;
-- Sambungkan akun ke toko CASH Q. Toko Pesanin milik owner yang belum tersambung dipakai terus, jadi pesanannya tidak hilang.
create function public.pm_cashq_sambung(p_user uuid, p_cashq_id uuid, p_cashq_store uuid, p_peran text, p_nama text, p_toko text) returns uuid language plpgsql security definer set search_path = '' as $$
declare v uuid; a public.pm_akun; r text := case when p_peran in ('owner','manager','admin') then p_peran else 'kasir' end;
begin
  perform pg_advisory_xact_lock(hashtextextended(p_cashq_store::text, 8));
  select id into v from public.pm_toko where cashq_store = p_cashq_store;
  select * into a from public.pm_akun where id = p_user;
  if v is null and a.id is not null and a.peran = 'owner' and r = 'owner' and exists (select 1 from public.pm_toko where id = a.toko and cashq_store is null) then v := a.toko; end if;
  if v is null then v := public.pm_toko_baru(p_toko); end if;
  update public.pm_toko set cashq_store = p_cashq_store where id = v;
  insert into public.pm_akun (id, toko, nama, peran, cashq_id) values (p_user, v, left(coalesce(p_nama, ''), 60), r, p_cashq_id)
  on conflict (id) do update set toko = excluded.toko, nama = excluded.nama, peran = excluded.peran, cashq_id = excluded.cashq_id, aktif = true;
  return v;
end $$;
-- Untuk aplikasi CASH Q: pesanan meja yang berjalan, dan tanda lunas.
create function public.pm_cashq_pesanan(p_cashq_store uuid) returns jsonb language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  update public.pm_toko set bayar_cashq = true where cashq_store = p_cashq_store and not bayar_cashq;
  select id into v from public.pm_toko where cashq_store = p_cashq_store;
  return public.pm_ringkas(v);
end $$;
create function public.pm_cashq_ubah(p_cashq_store uuid, p_id uuid, p_lunas boolean, p_batal boolean) returns boolean language plpgsql security definer set search_path = '' as $$
begin
  update public.pm_pesanan set lunas = case when p_batal then lunas else coalesce(p_lunas, lunas) end, tahap = case when p_batal and tahap in ('baru', 'siap') then 'batal' else tahap end, diubah = now()
  where id = p_id and toko = (select id from public.pm_toko where cashq_store = p_cashq_store);
  return found;
end $$;

-- ---------- izin ----------
do $$ declare f record; begin
  for f in select p.oid::regprocedure as s, p.proname from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname like 'pm\_%' loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.s);
    execute format('grant execute on function %s to service_role', f.s);
    if f.proname in ('pm_menu', 'pm_pesan', 'pm_status') then execute format('grant execute on function %s to anon, authenticated', f.s); end if;
    if f.proname in ('pm_saya', 'pm_riwayat', 'pm_laporan', 'pm_atur', 'pm_tahap', 'pm_menu_simpan', 'pm_menu_hapus') then execute format('grant execute on function %s to authenticated', f.s); end if;
  end loop;
end $$;
