-- Penutup celah: stok rebutan, pembatalan yang sudah dibayar, batas menu, karyawan yang sudah dikeluarkan, dan foto menu yang boros kuota.

-- Jumlah yang sudah dipesan tapi belum dibayar. Stok CASH Q baru berkurang waktu dibayar.
create function public.pm_dipesan(p_toko uuid) returns table (id text, n numeric) language sql stable security definer set search_path = '' as $$
  select e ->> 'id', sum((e ->> 'qty')::numeric) from public.pm_toko t join public.pm_pesanan p on p.toko = t.id, jsonb_array_elements(p.items) e
  where t.id = p_toko and t.bayar_cashq and not p.lunas and p.tahap <> 'batal' and p.dibuat > now() - interval '3 hours' group by 1 $$;

-- p_ringan: foto tidak ikut dikirim, hanya tandanya (fv). HP mengambil foto yang belum pernah diunduh lewat pm_foto.
create function public.pm_menu_isi(p_kode text, p_ringan boolean) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('nama', t.nama, 'meja', t.meja, 'buka', t.buka, 'cashq', t.bayar_cashq, 'pajak', t.pajak,
    'menu', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'nama', m.nama, 'harga', m.harga, 'jenis', m.jenis,
        'foto', case when p_ringan then '' else m.foto end, 'fv', case when m.foto <> '' then md5(m.foto) end, 'cashq', m.cashq,
        'habis', coalesce(m.stok - coalesce(d.n, 0) <= 0, false), 'laris', coalesce(l.n, 0)) order by m.id)
      from public.pm_menu_item m
      left join public.pm_dipesan(t.id) d on d.id = m.id
      left join (select e ->> 'id' as id, sum((e ->> 'qty')::numeric) as n from public.pm_pesanan p, jsonb_array_elements(p.items) e
        where p.toko = t.id and p.tahap <> 'batal' and p.dibuat > now() - interval '30 days' group by 1) l on l.id = m.id
      where m.toko = t.id and not m.hapus), '[]'::jsonb))
  from public.pm_toko t where t.kode = lower(btrim(p_kode)) $$;
create or replace function public.pm_menu(p_kode text) returns jsonb language sql stable security definer set search_path = '' as $$ select public.pm_menu_isi(p_kode, false) $$;
create function public.pm_menu_ringan(p_kode text) returns jsonb language sql stable security definer set search_path = '' as $$ select public.pm_menu_isi(p_kode, true) $$;
create function public.pm_foto(p_kode text, p_ids text[]) returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_object_agg(m.id, m.foto), '{}'::jsonb) from public.pm_menu_item m join public.pm_toko t on t.id = m.toko
  where t.kode = lower(btrim(p_kode)) and m.id = any (p_ids[1:8]) and not m.hapus and m.foto <> '' $$;

create or replace function public.pm_tahap(p_id uuid, p_tahap text) returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_tahap is null or p_tahap not in ('siap', 'selesai', 'batal') then raise exception 'Tahap tidak dikenal.'; end if;
  if p_tahap = 'batal' and exists (select 1 from public.pm_pesanan where id = p_id and toko = public.pm_store() and lunas) then
    raise exception 'Pesanan ini sudah dibayar. Batalkan transaksinya di CASH Q.'; end if;
  update public.pm_pesanan set tahap = p_tahap, diubah = now() where id = p_id and toko = public.pm_store() and tahap in ('baru', 'siap');
  if not found then raise exception 'Pesanan ini sudah tidak aktif.'; end if;
end $$;

-- Daftar karyawan CASH Q yang masih aktif, dari akun Owner atau Manager. Yang tidak ada di daftar langsung tidak bisa membuka toko di Pesanin.
create function public.pm_staf(p_store uuid, p_aktif jsonb) returns integer language plpgsql security definer set search_path = '' as $$
declare v uuid; n integer;
begin
  select id into v from public.pm_toko where cashq_store = p_store;
  if v is null or jsonb_typeof(p_aktif) is distinct from 'array' or jsonb_array_length(p_aktif) = 0 then return 0; end if;
  update public.pm_akun a set peran = case when e ->> 'role' in ('owner', 'manager', 'admin') then e ->> 'role' else 'kasir' end
  from jsonb_array_elements(p_aktif) e where a.toko = v and a.cashq_id = (e ->> 'id')::uuid;
  update public.pm_akun a set aktif = false where a.toko = v and a.cashq_id is not null and a.aktif
    and not exists (select 1 from jsonb_array_elements(p_aktif) e where (e ->> 'id')::uuid = a.cashq_id);
  get diagnostics n = row_count;
  return n;
end $$;

-- Stok yang ditawarkan sudah dikurangi pesanan yang belum dibayar.
create or replace function public.pm_pesan(p_id uuid, p_kode text, p_meja integer, p_nama text, p_items jsonb) returns jsonb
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
    select a.id, a.qty, a.catatan, m.nama, m.harga, m.stok - coalesce(d.n, 0) as stok
    from (select e ->> 'id' as id, sum(coalesce(public.pm_angka(e -> 'qty'), 0)) as qty,
        left(string_agg(nullif(btrim(e ->> 'catatan'), ''), ', '), 100) as catatan, min(u) as urut
      from jsonb_array_elements(p_items) with ordinality r (e, u) group by e ->> 'id') a
    left join public.pm_menu_item m on m.toko = t.id and m.id = a.id and not m.hapus
    left join public.pm_dipesan(t.id) d on d.id = a.id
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
create or replace function public.pm_menu_simpan(p_id text, p_nama text, p_harga numeric, p_jenis text, p_foto text, p_habis boolean) returns text
language plpgsql security definer set search_path = '' as $$
declare s uuid := public.pm_pengelola(); v_id text := coalesce(nullif(p_id, ''), 'p' || floor(extract(epoch from clock_timestamp()) * 1000)::bigint);
begin
  if exists (select 1 from public.pm_menu_item where toko = s and id = v_id and cashq) then raise exception 'Menu ini diatur di CASH Q.'; end if;
  if nullif(p_id, '') is not null and not exists (select 1 from public.pm_menu_item where toko = s and id = v_id and not hapus) then raise exception 'Menu ini sudah dihapus.'; end if;
  if nullif(btrim(p_nama), '') is null or p_harga is null or p_harga <= 0 or p_harga > 100000000 then raise exception 'Isi nama dan harga menu.'; end if;
  if coalesce(p_foto, '') <> '' and (length(p_foto) > 160000 or p_foto !~ '^data:image/(jpeg|png|webp);base64,[A-Za-z0-9+/=]+$') then raise exception 'Foto tidak bisa dipakai.'; end if;
  if nullif(p_id, '') is null and (select count(*) from public.pm_menu_item where toko = s and not hapus) >= 300 then raise exception 'Menu sudah mencapai 300.'; end if;
  insert into public.pm_menu_item (toko, id, nama, harga, jenis, foto, stok) values (s, v_id, left(btrim(p_nama), 60), round(p_harga), left(btrim(coalesce(p_jenis, '')), 30), coalesce(p_foto, ''), case when p_habis then 0 end)
  on conflict (toko, id) do update set nama = excluded.nama, harga = excluded.harga, jenis = excluded.jenis, foto = excluded.foto, stok = excluded.stok, hapus = false, diubah = now();
  return v_id;
end $$;
revoke execute on function public.pm_dipesan(uuid), public.pm_menu_isi(text, boolean), public.pm_menu_ringan(text), public.pm_foto(text, text[]), public.pm_staf(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.pm_menu_ringan(text), public.pm_foto(text, text[]) to anon, authenticated, service_role;
grant execute on function public.pm_dipesan(uuid), public.pm_menu_isi(text, boolean), public.pm_staf(uuid, jsonb) to service_role;
