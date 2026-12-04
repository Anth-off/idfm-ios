// Fabrique la pub TikTok avec voix off : pub-voix.html est filmée image par image (30 images par seconde, 1080 × 1920),
// puis ffmpeg y met le son : la voix (voix/<variante>.mp3), la musique en fond (sons/musique.mp3, baissée quand la voix
// parle) et les bruitages (sons/*.mp3) aux instants donnés par la page. Le tout est mis au niveau sonore de TikTok.
//
//   node marketing/tiktok/rendre-voix.js femme DOSSIER_DES_CAPTURES ICONE.png SORTIE.mp4
//   node marketing/tiktok/rendre-voix.js femme DOSSIER_DES_CAPTURES ICONE.png DOSSIER --images 0.5,3,6   (aperçus PNG)
//
// La voix et les horaires de ses mots viennent de voix.mjs (ElevenLabs) ; les captures, du test des captures de l'App
// Store (artefact « captures-app-store » du workflow TestFlight) ; l'icône : Ligne/Assets.xcassets/AppIcon.appiconset/.
const { chromium } = require('playwright');
const { spawn } = require('child_process');
const fs = require('fs');
const path = require('path');

const [variante, captures, icone, sortie, option, liste] = process.argv.slice(2);
if (!variante || !captures || !icone || !sortie) {
  console.error('usage : node rendre-voix.js VARIANTE DOSSIER_DES_CAPTURES ICONE.png SORTIE.mp4 [--images t1,t2,…]');
  process.exit(1);
}
const IPS = 30;
const fichier = p => 'file://' + path.resolve(p);
const ici = __dirname;
const voix = JSON.parse(fs.readFileSync(path.join(ici, 'voix', `${variante}.json`), 'utf8'));

(async () => {
  const navigateur = await chromium.launch();
  const page = await navigateur.newPage({ viewport: { width: 1080, height: 1920 }, deviceScaleFactor: 1 });
  const url = `${fichier(path.join(ici, 'pub-voix.html'))}?captures=${encodeURIComponent(fichier(captures))}&icone=${encodeURIComponent(fichier(icone))}`;
  await page.goto(url);
  const { duree, sons } = await page.evaluate(([v, n]) => window.demarrer(v, n), [voix, variante]);
  await page.waitForFunction(() => window.pret && [...document.images].every(i => i.complete && i.naturalWidth > 0), null, { timeout: 30000 });
  await page.evaluate(() => document.fonts.ready);

  if (option === '--images') {
    fs.mkdirSync(sortie, { recursive: true });
    for (const t of liste.split(',').map(Number)) {
      await page.evaluate(x => window.rendre(x), t);
      await page.screenshot({ path: path.join(sortie, `apercu-${t.toFixed(1)}.png`) });
    }
    await navigateur.close();
    console.log(`Aperçus : ${sortie} (vidéo de ${duree} s)`);
    return;
  }

  // Le son : voix, musique baissée sous la voix, bruitages, puis niveau de TikTok (-14 LUFS).
  const entrees = ['-i', path.join(ici, 'voix', `${variante}.mp3`)];
  const musique = path.join(ici, 'sons', 'musique.mp3');
  const avecMusique = fs.existsSync(musique) && process.env.SANS_MUSIQUE !== '1';
  if (avecMusique) entrees.push('-i', musique);
  const filtres = ['[1:a]aresample=44100,aformat=channel_layouts=stereo,asplit=2[voix][cle]'];
  const pistes = ['[voix]'];
  let n = avecMusique ? 3 : 2;
  if (avecMusique) {
    filtres.push(`[2:a]aresample=44100,aformat=channel_layouts=stereo,volume=0.32,afade=t=in:st=0:d=0.2,afade=t=out:st=${(duree - 1.2).toFixed(2)}:d=1.2[fond]`);
    filtres.push('[fond][cle]sidechaincompress=threshold=0.03:ratio=8:attack=15:release=350[musique]');
    pistes.push('[musique]');
  } else {
    filtres.push('[cle]anullsink');
  }
  sons.forEach(({ son, t, volume }, i) => {
    entrees.push('-i', path.join(ici, 'sons', `${son}.mp3`));
    const ms = Math.round(t * 1000);
    filtres.push(`[${n}:a]aresample=44100,aformat=channel_layouts=stereo,adelay=${ms}|${ms},volume=${volume}[b${i}]`);
    pistes.push(`[b${i}]`);
    n += 1;
  });
  filtres.push(`${pistes.join('')}amix=inputs=${pistes.length}:normalize=0:duration=longest[melange]`);
  filtres.push(`[melange]loudnorm=I=-14:TP=-1.5:LRA=11,aresample=44100,aformat=channel_layouts=stereo,atrim=0:${duree}[son]`);

  const ffmpeg = spawn('ffmpeg', [
    '-y', '-loglevel', 'error',
    '-f', 'image2pipe', '-framerate', String(IPS), '-i', '-',
    ...entrees,
    '-filter_complex', filtres.join(';'),
    '-map', '0:v', '-map', '[son]', '-t', String(duree),
    '-c:v', 'libx264', '-preset', 'slow', '-crf', '17', '-pix_fmt', 'yuv420p', '-profile:v', 'high',
    '-c:a', 'aac', '-b:a', '192k', '-movflags', '+faststart', sortie,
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
  console.log(`Vidéo : ${sortie} (${duree} s, ${images} images, voix ${voix.nomVoix})`);
})().catch(e => { console.error(e); process.exit(1); });
