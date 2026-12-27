// Pesanin: masuk dengan CASH Q, salin produk, daftar toko baru, dan pesanan meja untuk aplikasi CASH Q.
// Token CASH Q selalu diperiksa langsung ke server CASH Q, jadi fungsi ini memeriksa sendiri siapa yang memanggil.
import { createClient } from "npm:@supabase/supabase-js@2";

const CQ = "https://fpbdpiihxygjaqspcjka.supabase.co", CQK = "sb_publishable_KNVuDhoLGXh-rS-wLAOB3g_pl8blGD6";
const URL_ = Deno.env.get("SUPABASE_URL")!, KUNCI = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const op = { auth: { persistSession: false, autoRefreshToken: false } };
const db = createClient(URL_, KUNCI, op);
const H = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info", "Access-Control-Allow-Methods": "POST, OPTIONS", "Content-Type": "application/json" };
class Tolak extends Error { constructor(m: string, public kode = 400) { super(m); } }
const jawab = (v: unknown, s = 200) => new Response(JSON.stringify(v), { status: s, headers: H });
const acak = () => crypto.randomUUID() + crypto.randomUUID();
async function rpc(f: string, b: Record<string, unknown>) {
  const { data, error } = await db.rpc(f, b);
  if (error) { console.error(f, error.message); throw new Tolak("Server sedang bermasalah. Coba lagi.", 500); }
  return data;
}
async function cq(p: string, token: string) {
  const r = await fetch(CQ + p, { headers: { apikey: CQK, Authorization: "Bearer " + token } });
  if (r.status === 401 || r.status === 403) throw new Tolak("Sesi CASH Q berakhir. Masuk lagi.", 401);
  if (!r.ok) throw new Tolak("Server CASH Q belum bisa dihubungi. Coba lagi.", 502);
  return r.json();
}
// Siapa pemilik token CASH Q ini
async function periksa(token: unknown) {
  if (typeof token !== "string" || token.length < 20 || token.length > 4000) throw new Tolak("Masuk ke CASH Q dulu.", 401);
  const u = await cq("/auth/v1/user", token);
  if (!u?.id || !u.email) throw new Tolak("Akun CASH Q tidak dikenali.", 401);
  const [p] = await cq(`/rest/v1/profiles?id=eq.${u.id}&select=name,role,approved,store_id`, token);
  if (!p?.approved || !p.store_id) {
    await db.from("pm_akun").update({ aktif: false }).eq("cashq_id", u.id);
    throw new Tolak("Akun CASH Q ini belum aktif. Hubungi Owner.", 403);
  }
  return { u, p };
}
async function salin(toko: string, store: string, token: string) {
  const produk: unknown[] = [];
  for (let i = 0; i < 10; i++) {
    const a = await cq(`/rest/v1/oq_items?store_id=eq.${store}&coll=eq.products&deleted=is.false&select=data&order=id&limit=200&offset=${i * 200}`, token);
    produk.push(...a.map((x: { data: unknown }) => x.data));
    if (a.length < 200) break;
  }
  const [s] = await cq(`/rest/v1/oq_items?store_id=eq.${store}&coll=eq.set&id=eq.main&deleted=is.false&select=data`, token);
  return rpc("pm_cashq_salin", { p_toko: toko, p_nama: s?.data?.store ?? null, p_pajak: Number(s?.data?.tax) || 0, p_produk: produk });
}

// Karyawan yang sudah dinonaktifkan atau dihapus di CASH Q ikut kehilangan akses di Pesanin
async function staf(p: { role: string; store_id: string }, token: string) {
  if (p.role !== "owner" && p.role !== "manager") return;
  const a = await cq(`/rest/v1/profiles?store_id=eq.${p.store_id}&approved=is.true&select=id,role&limit=1000`, token);
  if (Array.isArray(a) && a.length && a.length < 1000) await rpc("pm_staf", { p_store: p.store_id, p_aktif: a });
}
// Hanya admin OQVANTA Kontrol. Yang menentukan server CASH Q, tempat daftar adminnya disimpan.
async function admin(token: unknown) {
  if (typeof token !== "string" || token.length < 20 || token.length > 4000) throw new Tolak("Masuk ke OQVANTA Kontrol dulu.", 401);
  const r = await fetch(CQ + "/rest/v1/rpc/oq_is_admin", { method: "POST", headers: { apikey: CQK, Authorization: "Bearer " + token, "Content-Type": "application/json" }, body: "{}" });
  if (r.status >= 500) throw new Tolak("Server OQVANTA Kontrol belum bisa dihubungi. Coba lagi.", 502);
  if (!r.ok || (await r.json()) !== true) throw new Tolak("Akun ini bukan admin OQVANTA.", 403);
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: H });
  try {
    if (req.method !== "POST") throw new Tolak("Tidak dikenali.", 405);
    const b = await req.json().catch(() => ({}));

    if (b.aksi === "masuk") {
      const { u, p } = await periksa(b.token);
      let a = await rpc("pm_cari_akun", { p_email: u.email, p_cashq: u.id });
      if (!a) {
        const { data, error } = await db.auth.admin.createUser({ email: u.email, email_confirm: true, password: acak() });
        if (error) throw new Tolak("Akun belum bisa dibuat. Coba lagi.", 500);
        a = { id: data.user.id, email: data.user.email };
      } else if (!a.sambung) {
        if (!u.email_confirmed_at) throw new Tolak("Verifikasi email Anda di CASH Q dulu.", 403);
        // Email yang belum pernah dibuktikan pemiliknya: password lamanya dicabut supaya orang lain tidak bisa ikut masuk
        if (a.belum) await db.auth.admin.updateUserById(a.id, { password: acak(), email_confirm: true, app_metadata: { belum_verifikasi: null } });
      }
      const toko = await rpc("pm_cashq_sambung", { p_user: a.id, p_cashq_id: u.id, p_cashq_store: p.store_id, p_peran: p.role, p_nama: p.name ?? "", p_toko: p.name ?? "Toko" });
      const produk = await salin(toko, p.store_id, b.token);
      await staf(p, b.token);
      const l = await db.auth.admin.generateLink({ type: "magiclink", email: a.email });
      if (l.error) throw new Tolak("Belum bisa masuk. Coba lagi.", 500);
      const s = await createClient(URL_, KUNCI, op).auth.verifyOtp({ type: "magiclink", token_hash: l.data.properties.hashed_token });
      if (s.error || !s.data.session) throw new Tolak("Belum bisa masuk. Coba lagi.", 500);
      const { access_token, refresh_token, expires_in } = s.data.session;
      return jawab({ access_token, refresh_token, expires_in, produk });
    }

    if (b.aksi === "sinkron" || b.aksi === "pesanan" || b.aksi === "ubah") {
      const { u, p } = await periksa(b.token);
      if (b.aksi === "pesanan") return jawab(await rpc("pm_cashq_pesanan", { p_cashq_store: p.store_id }));
      if (b.aksi === "ubah") {
        if (!/^[0-9a-f-]{36}$/i.test(String(b.id))) throw new Tolak("Pesanan tidak ditemukan.");
        return jawab({ ok: await rpc("pm_cashq_ubah", { p_cashq_store: p.store_id, p_id: b.id, p_lunas: b.lunas === true ? true : null, p_batal: b.batal === true }) });
      }
      const { data } = await db.from("pm_akun").select("toko, pm_toko!inner(cashq_store)").eq("cashq_id", u.id).eq("pm_toko.cashq_store", p.store_id).maybeSingle();
      if (!data) throw new Tolak("Masuk dengan CASH Q dulu.", 401);
      const produk = await salin(data.toko, p.store_id, b.token);
      await staf(p, b.token);
      return jawab({ produk });
    }

    if (b.aksi === "kontrol") {
      await admin(b.token);
      if (b.minta === "notif") return jawab(await rpc("pm_kontrol_notif", {}));
      if (b.minta === "kirim") {
        const judul = String(b.judul ?? "").trim(), isi = String(b.isi ?? "").trim(), untuk = String(b.untuk ?? "semua");
        if (judul.length < 2 || judul.length > 80 || isi.length > 600 || !["semua", "owner", "karyawan"].includes(untuk)) throw new Tolak("Judul 2 sampai 80 huruf, isi paling banyak 600 huruf.");
        const { data, error } = await db.from("pm_notif").insert({ judul, isi, untuk }).select().single();
        if (error) { console.error(error.message); throw new Tolak("Notifikasi belum terkirim. Coba lagi.", 500); }
        return jawab(data);
      }
      if (b.minta === "tarik") {
        if (!/^[0-9a-f-]{36}$/i.test(String(b.id))) throw new Tolak("Notifikasi tidak ditemukan.");
        const { error } = await db.from("pm_notif").delete().eq("id", b.id);
        if (error) throw new Tolak("Notifikasi belum bisa ditarik. Coba lagi.", 500);
        return jawab({ ok: true });
      }
      if (b.minta === "rujukan") return jawab(await rpc("pm_kontrol_rujukan", {}));
      throw new Tolak("Tidak dikenali.");
    }

    if (b.aksi === "daftar") {
      const email = String(b.email ?? "").trim().toLowerCase(), nama = String(b.nama ?? "").trim(), toko = String(b.toko ?? "").trim(), sandi = String(b.password ?? "");
      if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email) || email.length > 120 || /@karyawan\./.test(email)) throw new Tolak("Email tidak valid.");
      if (!nama || !toko || toko.length > 40) throw new Tolak("Isi nama Anda dan nama toko.");
      if (sandi.length < 8 || sandi.length > 72) throw new Tolak("Password minimal 8 karakter.");
      const ref = String(b.ref ?? "").trim().toUpperCase();
      if (ref) {
        const r = /^[A-Z0-9]{4,12}$/.test(ref) ? await fetch(CQ + "/rest/v1/rpc/oq_referral_cek", { method: "POST", headers: { apikey: CQK, "Content-Type": "application/json" }, body: JSON.stringify({ p_kode: ref }) }) : null;
        if (r && !r.ok) throw new Tolak("Kode referral belum bisa diperiksa. Coba lagi.", 502);
        if (!r || (await r.json()) === null) throw new Tolak("Kode referral tidak ditemukan atau sudah tidak aktif. Periksa lagi atau kosongkan.");
      }
      const ip = req.headers.get("cf-connecting-ip") || (req.headers.get("x-forwarded-for") ?? "").split(",").pop()!.trim() || "x";
      if (!(await rpc("pm_batasi", { p_kunci: "daftar:" + ip, p_maks: 5 })) || !(await rpc("pm_batasi", { p_kunci: "daftar", p_maks: 300 }))) throw new Tolak("Terlalu banyak pendaftaran hari ini. Coba lagi besok.", 429);
      const { data, error } = await db.auth.admin.createUser({ email, password: sandi, email_confirm: true, app_metadata: { belum_verifikasi: true } });
      if (error) throw new Tolak(/already|exist/i.test(error.message) ? "Email ini sudah punya akun. Langsung masuk saja." : /password/i.test(error.message) ? "Password terlalu mudah ditebak. Coba yang lain." : "Belum bisa mendaftar. Coba lagi.");
      const d = await db.rpc("pm_daftarkan", { p_user: data.user.id, p_nama: nama, p_toko: toko });
      if (d.error) { console.error(d.error.message); await db.auth.admin.deleteUser(data.user.id); throw new Tolak("Belum bisa mendaftar. Coba lagi.", 500); }
      if (ref) {
        const a = await db.from("pm_akun").select("toko").eq("id", data.user.id).single();
        const t = a.data && await db.from("pm_toko").update({ ref }).eq("id", a.data.toko);
        if (!t || t.error) console.error("ref", ref, a.error?.message ?? t?.error?.message);
      }
      return jawab({ ok: true });
    }
    throw new Tolak("Tidak dikenali.");
  } catch (e) {
    if (e instanceof Tolak) return jawab({ message: e.message }, e.kode);
    console.error(e);
    return jawab({ message: "Server sedang bermasalah. Coba lagi." }, 500);
  }
});
