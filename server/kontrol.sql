-- Pesanin <-> OQVANTA Kontrol: notifikasi dan kode referral.
alter table public.pm_toko add column ref text check (ref ~ '^[A-Z0-9]{4,12}$');
create index pm_toko_ref on public.pm_toko (ref) where ref is not null;
create table public.pm_notif (
  id     uuid primary key default gen_random_uuid(),
  judul  text not null check (char_length(btrim(judul)) between 2 and 80),
  isi    text not null default '' check (char_length(isi) <= 600),
  untuk  text not null default 'semua' check (untuk in ('semua','owner','karyawan')),
  dibuat timestamptz not null default now()
);
create table public.pm_notif_dibaca (
  notif uuid not null references public.pm_notif (id) on delete cascade,
  akun  uuid not null references public.pm_akun (id) on delete cascade,
  waktu timestamptz not null default now(),
  primary key (notif, akun)
);
create index pm_notif_dibaca_akun on public.pm_notif_dibaca (akun);
alter table public.pm_notif enable row level security;
alter table public.pm_notif_dibaca enable row level security;
revoke all on public.pm_notif, public.pm_notif_dibaca from anon, authenticated;
grant all on public.pm_notif, public.pm_notif_dibaca to service_role;
grant select, update on public.pm_toko, public.pm_akun to service_role;

create function public.pm_notif_ambil() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x.dibuat desc), '[]'::jsonb) from (
    select n.id, n.judul, n.isi, n.dibuat, b.akun is not null as dibaca
    from public.pm_akun a
    join public.pm_notif n on n.dibuat >= a.dibuat and n.dibuat > now() - interval '60 days'
      and n.untuk in ('semua', case when a.peran = 'owner' then 'owner' else 'karyawan' end)
    left join public.pm_notif_dibaca b on b.notif = n.id and b.akun = a.id
    where a.id = auth.uid() and a.aktif order by n.dibuat desc limit 50) x $$;
create function public.pm_notif_baca(p_ids uuid[]) returns void language sql security definer set search_path = '' as $$
  insert into public.pm_notif_dibaca (notif, akun)
  select n.id, a.id from public.pm_notif n join public.pm_akun a on a.id = auth.uid() and a.aktif where n.id = any (p_ids[1:50])
  on conflict do nothing $$;
create function public.pm_kontrol_notif() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x.dibuat desc), '[]'::jsonb) from (
    select n.*, (select count(*) from public.pm_notif_dibaca b where b.notif = n.id) as dibaca
    from public.pm_notif n order by n.dibuat desc limit 50) x $$;
create function public.pm_kontrol_rujukan() returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_object_agg(x.ref, x.d), '{}'::jsonb) from (
    select t.ref, jsonb_build_object('total', count(*),
      'bulan_ini', count(*) filter (where t.dibuat >= date_trunc('month', now() at time zone 'Asia/Jakarta') at time zone 'Asia/Jakarta'),
      'toko', jsonb_agg(jsonb_build_object('toko', t.nama, 'masuk', t.dibuat, 'terakhir', (select max(p.dibuat) from public.pm_pesanan p where p.toko = t.id)) order by t.dibuat desc)) as d
    from public.pm_toko t where t.ref is not null group by t.ref) x $$;
revoke execute on function public.pm_notif_ambil(), public.pm_notif_baca(uuid[]), public.pm_kontrol_notif(), public.pm_kontrol_rujukan() from public, anon, authenticated;
grant execute on function public.pm_notif_ambil(), public.pm_notif_baca(uuid[]) to authenticated;
grant execute on function public.pm_kontrol_notif(), public.pm_kontrol_rujukan() to service_role;
