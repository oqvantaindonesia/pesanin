# Pesanin by OQVANTA

Pesan dari meja lewat scan QR, bayar di kasir.

- **Pembeli**: scan QR, terbuka di Chrome (`index.html` lewat GitHub Pages). Tidak perlu aplikasi dan tidak perlu akun.
- **Penjual**: aplikasi Android (Capacitor) yang dirakit dari `index.html` yang sama.

## Ambil aplikasinya
Tab **Actions** > **Aplikasi Android** > run paling atas > bagian **Artifacts** > **Pesanin-apk**.

## Kunci tanda tangan
Isi di Settings > Secrets and variables > Actions, sama seperti di repo oqvanta-pos: `KEYSTORE_BASE64` dan `KEYSTORE_PASSWORD`.
Selama belum diisi, hasilnya bernama `Pesanin-UJI` dan hanya untuk dicoba: tiap versi baru harus uninstall dulu.

## Tersambung ke OQVANTA Kontrol
Iklan pembuka, notifikasi, kode referral, jumlah pengguna, dan halaman yang dibuka. Kode aplikasinya `pesanin`.

## Isi folder
- `index.html`: seluruh tampilan
- `skrip/`: menyiapkan dan mencoba aplikasi Android
- `server/`: database dan fungsi server Pesanin (Supabase)
