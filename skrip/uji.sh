#!/usr/bin/env bash
# Pasang APK di Android tiruan, buka, lalu cek halaman masuk dan daftar. Dipakai oleh GitHub Actions.
set -uo pipefail
APK="$1"; ID="$2"; N=0; mkdir -p uji
export ANDROID_AVD_HOME="$HOME/.android/avd"; mkdir -p "$ANDROID_AVD_HOME"
S="$ANDROID_HOME/cmdline-tools/latest/bin"; IMG="system-images;android-34;google_apis;x86_64"
echo 'KERNEL=="kvm", GROUP="kvm", MODE="0666", OPTIONS+="static_node=kvm"' | sudo tee /etc/udev/rules.d/99-kvm.rules >/dev/null
sudo udevadm control --reload-rules; sudo udevadm trigger --name-match=kvm
yes | "$S/sdkmanager" --licenses >/dev/null 2>&1
"$S/sdkmanager" --install "$IMG" emulator platform-tools >/dev/null
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$PATH"
echo no | "$S/avdmanager" create avd -n uji -k "$IMG" -d pixel_5 --force >/dev/null
emulator -avd uji -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader_indirect -memory 4096 -cores 4 >uji/emu.log 2>&1 &
timeout 180 adb wait-for-device || { cat uji/emu.log; "$S/avdmanager" list avd; echo "::error title=Uji APK::Android tiruan tidak menyala"; exit 1; }
for i in $(seq 90); do [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && break; sleep 4; done
adb shell input keyevent 82
# animasi dimatikan supaya isi layar bisa dibaca
for x in window_animation_scale transition_animation_scale animator_duration_scale; do adb shell settings put global $x 0; done
ok(){ echo "::notice title=Uji APK::OK - $1"; }; gagal(){ echo "::error title=Uji APK::GAGAL - $1"; N=1; }
lihat(){ for i in $(seq 12); do timeout 40 adb shell uiautomator dump /sdcard/u.xml 2>&1 | tail -1; adb pull /sdcard/u.xml uji/u.xml >/dev/null 2>&1; grep -qi "$1" uji/u.xml && return 0; sleep 3; done; grep -o 'text="[^"]\+"' uji/u.xml | head -20; return 1; }
ketuk(){ python3 - "$1" <<'P' | xargs -r adb shell input tap
import re,sys,html
x=html.unescape(open('uji/u.xml',encoding='utf8').read())
for m in re.finditer(r'<node [^>]*?>',x):
    n=m[0]; t=re.search(r' text="([^"]*)"',n); d=re.search(r'content-desc="([^"]*)"',n); b=re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"',n)
    if b and sys.argv[1].lower() in ((t[1] if t else '')+(d[1] if d else '')).lower():
        a=list(map(int,b.groups())); print((a[0]+a[2])//2,(a[1]+a[3])//2); break
P
sleep 2; }
adb install -g -r "$APK" && ok "APK terpasang" || gagal "APK tidak bisa dipasang"
# ringankan Android tiruan: layanan Google dan pesan "tidak merespons" dimatikan supaya tidak menutupi aplikasi
adb shell settings put global hide_error_dialogs 1
for x in com.google.android.gms com.google.android.googlequicksearchbox com.android.vending com.google.android.apps.photos com.google.android.youtube com.google.android.gm; do adb shell pm disable-user --user 0 $x >/dev/null 2>&1; done
# tunggu layar utama Android selesai dulu, kalau tidak dia muncul menutupi aplikasi
for i in $(seq 30); do adb shell dumpsys window | grep -m1 mCurrentFocus | grep -qi launcher && break; sleep 3; done; sleep 15
adb logcat -c; depan(){ adb shell dumpsys window | grep mCurrentFocus | grep -q "$ID"; }
for i in 1 2 3; do adb shell am start -W -n "$ID/.MainActivity" | grep -E "Status|TotalTime"; sleep 12; depan && break; adb shell dumpsys window | grep mCurrentFocus; adb shell dumpsys activity activities | grep -m2 -i resumed; done
depan && ok "Aplikasi terbuka di depan (percobaan $i)" || gagal "Aplikasi tidak tampil di depan"
adb exec-out screencap -p > uji/1-awal.png
echo "beban: $(adb shell uptime)"; adb shell top -b -n 2 -d 4 -m 6 -o PID,%CPU,ARGS | grep -v "^$" | tail -7
lihat "Masuk dengan CASH Q" && ok "Halaman awal tampil" || gagal "Halaman awal tidak tampil"
ketuk "Masuk dengan CASH Q"; lihat "ID karyawan\|Email atau ID\|Password" && ok "Masuk CASH Q tampil" || gagal "Masuk CASH Q tidak tampil"; adb exec-out screencap -p > uji/2-cashq.png
# tekan kembali pertama menutup keyboard, yang kedua kembali ke halaman awal
adb shell input keyevent 4; sleep 2; timeout 40 adb shell uiautomator dump /sdcard/u.xml >/dev/null 2>&1; adb pull /sdcard/u.xml uji/u.xml >/dev/null 2>&1; grep -q "Daftar toko baru" uji/u.xml || { adb shell input keyevent 4; sleep 2; }
lihat "Daftar toko baru" && ok "Tombol kembali HP bekerja" || gagal "Tombol kembali HP tidak bekerja"
ketuk "Daftar toko baru"; lihat "Kode referral" && ok "Daftar toko tampil" || gagal "Daftar toko tidak tampil"; adb exec-out screencap -p > uji/3-daftar.png
adb shell input keyevent 4; sleep 2; depan && ok "Aplikasi tetap terbuka" || gagal "Aplikasi tertutup"
adb shell input keyevent 3; sleep 3; adb shell monkey -p "$ID" -c android.intent.category.LAUNCHER 1 >/dev/null; sleep 4
[ -n "$(adb shell pidof "$ID")" ] && ok "Aplikasi tetap hidup setelah ditinggal lalu dibuka lagi" || gagal "Aplikasi mati"
python3 -m pip install -q pillow --break-system-packages 2>/dev/null; python3 - <<'P' || true
import base64,io
from PIL import Image
for n in ('1-awal','3-daftar'):
    im=Image.open(f'uji/{n}.png').convert('RGB'); im=im.resize((360,im.height*360//im.width)); b=io.BytesIO(); im.save(b,'JPEG',quality=60)
    print('FOTO',n,base64.b64encode(b.getvalue()).decode())
P
adb logcat -d > uji/log.txt;
if [ $N = 1 ]; then echo "=== catatan Android ==="; grep -nE "FATAL|Fatal signal|DEBUG  *:|am_crash|ANR in|Force finishing|Process .*died|has died|Renderer|chromium|Capacitor|ActivityTaskManager|Killing|lowmemorykiller|WindowManager: .*oqvanta" uji/log.txt | cut -c1-230 | grep -v 'Davey\|nativeloader\|WindowManager:' | head -60; fi
 if grep -A12 "FATAL EXCEPTION" uji/log.txt | grep -q "$ID"; then gagal "Aplikasi crash: $(grep -A4 'FATAL EXCEPTION' uji/log.txt | tail -3 | tr '\n' ' ')"; else ok "Tidak ada crash"; fi
echo "::notice title=Uji APK::$(adb shell dumpsys package "$ID" | grep -m1 versionName | xargs), WebView $(adb shell dumpsys webviewupdate | grep -m1 'Current WebView' | xargs)"
exit $N
