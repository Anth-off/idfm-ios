// Fabrique la pub TikTok : la page pub.html est filmée image par image par Chromium (30 images par seconde,
// 1080 × 1920), puis ffmpeg en fait une vidéo H.264 avec une piste son vide (le son s'ajoute dans TikTok).
//
//   node marketing/tiktok/rendre.js DOSSIER_DES_CAPTURES ICONE.png SORTIE.mp4
//   node marketing/tiktok/rendre.js DOSSIER_DES_CAPTURES ICONE.png DOSSIER --images 1.5,4.5,8   (aperçus PNG)
//   VERSION_PUB=courte node marketing/tiktok/rendre.js …   (la version de 13 s)
//
// Les captures sont celles du test des captures de l'App Store (artefact « captures-app-store » du workflow
// TestFlight, avec « captures » coché) ; l'icône : Ligne/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png.
const { chromium } = require('playwright');
const { spawn } = require('child_process');
const fs = require('fs');
const path = require('path');

const [captures, icone, sortie, option, liste] = process.argv.slice(2);
if (!captures || !icone || !sortie) {
  console.error('usage : node rendre.js DOSSIER_DES_CAPTURES ICONE.png SORTIE.mp4 [--images t1,t2,…]');
  process.exit(1);
}
const IPS = 30;
const fichier = p => 'file://' + path.resolve(p);

(async () => {
  const navigateur = await chromium.launch();
  const page = await navigateur.newPage({ viewport: { width: 1080, height: 1920 }, deviceScaleFactor: 1 });
  // VERSION_PUB=courte : la version de 13 s (l'app visible dès la première image).
  const version = process.env.VERSION_PUB === 'courte' ? 'courte' : 'longue';
  const url = `${fichier(path.join(__dirname, 'pub.html'))}?captures=${encodeURIComponent(fichier(captures))}&icone=${encodeURIComponent(fichier(icone))}&version=${version}`;
  await page.goto(url);
  await page.waitForFunction(() => window.pret === true || window.erreur, null, { timeout: 30000 });
  const erreur = await page.evaluate(() => window.erreur);
  if (erreur) throw new Error(erreur);
  const duree = await page.evaluate(() => window.DUREE);

  if (option === '--images') {
    fs.mkdirSync(sortie, { recursive: true });
    for (const t of liste.split(',').map(Number)) {
      await page.evaluate(x => window.rendre(x), t);
      await page.screenshot({ path: path.join(sortie, `apercu-${t.toFixed(1)}.png`) });
    }
    await navigateur.close();
    return;
  }

  const ffmpeg = spawn('ffmpeg', [
    '-y', '-loglevel', 'error',
    '-f', 'image2pipe', '-framerate', String(IPS), '-i', '-',
    '-f', 'lavfi', '-i', 'anullsrc=r=44100:cl=stereo',
    '-shortest', '-map', '0:v', '-map', '1:a',
    '-c:v', 'libx264', '-preset', 'slow', '-crf', '17', '-pix_fmt', 'yuv420p', '-profile:v', 'high',
    '-c:a', 'aac', '-b:a', '128k', '-movflags', '+faststart', sortie,
  ], { stdio: ['pipe', 'inherit', 'inherit'] });
  const fini = new Promise((ok, ko) => ffmpeg.on('close', code => (code === 0 ? ok() : ko(new Error(`ffmpeg : ${code}`)))));

  const images = Math.round(duree * IPS);
  for (let i = 0; i < images; i++) {
    await page.evaluate(x => window.rendre(x), i / IPS);
    const image = await page.screenshot({ type: 'png' });
    if (!ffmpeg.stdin.write(image)) await new Promise(ok => ffmpeg.stdin.once('drain', ok));
    if (i % 90 === 0) console.log(`image ${i}/${images}`);
  }
  ffmpeg.stdin.end();
  await fini;
  await navigateur.close();
  console.log(`Vidéo : ${sortie} (${duree} s, ${images} images)`);
})().catch(e => { console.error(e); process.exit(1); });
