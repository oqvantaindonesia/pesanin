-- Pesanin <-> kasir CASH Q: daftar pesanan untuk kasir, dan tanda lunas atau batal dari kasir.
-- Yang belum dibayar tetap tampil walaupun makanannya sudah diambil.
create function public.pm_kasir() returns jsonb language plpgsql security definer set search_path = '' as $$
declare v uuid;
begin
  select t.id into v from public.pm_akun a join public.pm_toko t on t.id = a.toko where a.id = auth.uid() and a.aktif and t.cashq_store is not null;
  if v is null then return null; end if;
  update public.pm_toko set bayar_cashq = true where id = v and not bayar_cashq;
  return (select jsonb_build_object('kode', t.kode, 'nama', t.nama, 'meja', t.meja, 'buka', t.buka,
    'pesanan', coalesce((select jsonb_agg(public.pm_baris(o) order by o.dibuat) from (
      select * from public.pm_pesanan p where p.toko = v and p.tahap <> 'batal'
        and ((not p.lunas and p.dibuat > now() - interval '2 days') or (p.tahap in ('baru', 'siap') and p.dibuat > now() - interval '1 day'))
      order by p.dibuat desc limit 200) o), '[]'::jsonb)) from public.pm_toko t where t.id = v);
end $$;
create function public.pm_bayar(p_id uuid, p_batal boolean default false) returns boolean language plpgsql security definer set search_path = '' as $$
begin
  update public.pm_pesanan p set lunas = p.lunas or not p_batal, tahap = case when p_batal then 'batal' else p.tahap end, diubah = now()
  where p.id = p_id and p.tahap <> 'batal'
    and p.toko = (select t.id from public.pm_akun a join public.pm_toko t on t.id = a.toko where a.id = auth.uid() and a.aktif and t.cashq_store is not null);
  return found;
end $$;
revoke execute on function public.pm_kasir(), public.pm_bayar(uuid, boolean) from public, anon;
grant execute on function public.pm_kasir(), public.pm_bayar(uuid, boolean) to authenticated, service_role;
-- Stok terbaru dari kasir CASH Q: {"id produk": jumlah}. Tanpa menyalin foto, jadi ringan dan cepat.
create function public.pm_stok(p_stok jsonb) returns integer language plpgsql security definer set search_path = '' as $$
declare v uuid; n integer;
begin
  select t.id into v from public.pm_akun a join public.pm_toko t on t.id = a.toko where a.id = auth.uid() and a.aktif and t.cashq_store is not null;
  if v is null or jsonb_typeof(p_stok) is distinct from 'object' then return 0; end if;
  update public.pm_menu_item m set stok = public.pm_angka(e.value), diubah = now()
  from jsonb_each(p_stok) e where m.toko = v and m.cashq and not m.hapus and m.id = e.key and m.stok is distinct from public.pm_angka(e.value);
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.pm_stok(jsonb) from public, anon;
grant execute on function public.pm_stok(jsonb) to authenticated, service_role;
