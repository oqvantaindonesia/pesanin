// Dijalankan GitHub setelah `cap add android`: nomor versi, tanda tangan, dan pengaturan aman.
import fs from 'fs';
const n=parseInt(process.argv[2]||'1',10);
let f='android/app/build.gradle',g=fs.readFileSync(f,'utf8');
g=g.replace(/versionCode\s+\d+/,`versionCode ${n}`).replace(/versionName\s+"[^"]*"/,`versionName "1.0.${n}"`);
if(!g.includes(`versionCode ${n}`))throw new Error('versionCode tidak ditemukan');
g+=`
android {
    signingConfigs {
        pesanin {
            storeFile file(System.getenv("KS_FILE") ?: "tidak-ada.keystore")
            storePassword System.getenv("KS_PASS")
            keyAlias System.getenv("KS_ALIAS")
            keyPassword System.getenv("KS_KEYPASS")
        }
    }
    buildTypes { release { signingConfig signingConfigs.pesanin } }
}
`;
fs.writeFileSync(f,g);
f='android/app/src/main/AndroidManifest.xml';let m=fs.readFileSync(f,'utf8');
m=m.replace('android:allowBackup="true"','android:allowBackup="false"');
if(!m.includes('POST_NOTIFICATIONS'))m=m.replace('<application','<uses-permission android:name="android.permission.POST_NOTIFICATIONS" />\n    <application');
fs.writeFileSync(f,m);// Isi aplikasi selalu pas di antara bar jam dan bar bawah, sama di semua versi Android
fs.writeFileSync('android/app/src/main/java/com/oqvanta/pesanin/MainActivity.java',fs.readFileSync('skrip/MainActivity.java'));
console.log('versi',n);
