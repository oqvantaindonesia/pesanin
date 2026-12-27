// Salin index.html ke www untuk aplikasi Android. Huruf dan pembuat QR ikut ditanam, jadi tidak perlu diunduh saat dibuka.
import fs from 'fs';
let h=fs.readFileSync('index.html','utf8');
const ganti=(pola,isi)=>{if((h.match(new RegExp(pola,'g'))||[]).length!==1)throw new Error('Bagian ini tidak ketemu di index.html: '+pola);h=h.replace(new RegExp(pola),()=>isi)};
fs.rmSync('www',{recursive:true,force:true});fs.mkdirSync('www/huruf',{recursive:true});
let css='';
for(const w of[400,500,600,700,800]){const f=`figtree-latin-${w}-normal.woff2`;fs.copyFileSync('node_modules/@fontsource/figtree/files/'+f,'www/huruf/'+f);css+=`@font-face{font-family:Figtree;font-weight:${w};font-display:block;src:url(huruf/${f}) format("woff2")}`}
fs.writeFileSync('www/huruf.css',css);
fs.copyFileSync('node_modules/qrcode-generator/qrcode.js','www/qrcode.js');
ganti('<link rel="stylesheet" href="https://fonts\\.googleapis\\.com[^>]*>','<link rel="stylesheet" href="huruf.css">');
ganti('<script src="https://cdnjs[^>]*></script>','<script src="qrcode.js"></script>');
h=h.replace(/<link rel="preconnect"[^>]*>/g,'');
for(const f of['logo-ikon.png','logo-tulisan.png','mangkuk.webp'])fs.copyFileSync(f,'www/'+f);
fs.writeFileSync('www/index.html',h);
console.log('www siap',Math.round(h.length/1024)+' KB');
