// Voix off des pubs TikTok, avec ElevenLabs : le texte de chaque variante (textes-voix.json) devient une voix
// réaliste (voix/<variante>.mp3) et l'heure de chaque mot (voix/<variante>.json), pour caler les sous-titres et les
// changements de scène sur la voix. Les bruitages (sons/*.mp3) viennent aussi d'ElevenLabs.
//
//   ELEVENLABS_API_KEY=… node marketing/tiktok/voix.mjs            (toutes les variantes et les bruitages)
//   ELEVENLABS_API_KEY=… node marketing/tiktok/voix.mjs femme      (une seule variante)
//
// Derrière le proxy de Claude Code, la clé est ajoutée par le proxy : ELEVENLABS_API_KEY=proxy-injected.
import { mkdirSync, readFileSync, writeFileSync, existsSync } from 'node:fs';

const API = 'https://api.elevenlabs.io/v1';
const KEY = process.env.ELEVENLABS_API_KEY;
if (!KEY) {
  console.error('ELEVENLABS_API_KEY manquante');
  process.exit(1);
}
const ici = new URL('./', import.meta.url);
const config = JSON.parse(readFileSync(new URL('textes-voix.json', ici), 'utf8'));
const seule = process.argv[2];

async function appel(chemin, corps) {
  const reponse = await fetch(`${API}${chemin}`, {
    method: 'POST',
    headers: { 'xi-api-key': KEY, 'content-type': 'application/json' },
    body: JSON.stringify(corps),
  });
  if (!reponse.ok) throw new Error(`${chemin} : ${reponse.status} ${(await reponse.text()).slice(0, 300)}`);
  return reponse;
}

/** Les mots et leurs heures, d'après l'alignement caractère par caractère d'ElevenLabs. */
export function motsAlignes(alignement) {
  const { characters: c, character_start_times_seconds: debut, character_end_times_seconds: fin } = alignement;
  const mots = [];
  let courant = null;
  for (let i = 0; i < c.length; i++) {
    if (/\s/.test(c[i])) {
      courant = null;
      continue;
    }
    if (!courant) {
      courant = { texte: '', debut: debut[i], fin: fin[i] };
      mots.push(courant);
    }
    courant.texte += c[i];
    courant.fin = fin[i];
  }
  // La ponctuation isolée (« ! », « ? », « : ») se colle au mot d'avant, comme à l'écrit.
  return mots.reduce((liste, mot) => {
    if (liste.length && !/[\p{L}\p{N}]/u.test(mot.texte)) {
      const avant = liste[liste.length - 1];
      avant.texte += ` ${mot.texte}`;
      avant.fin = mot.fin;
    } else {
      liste.push(mot);
    }
    return liste;
  }, []);
}

async function voix(variante) {
  const reponse = await appel(`/text-to-speech/${variante.voix}/with-timestamps?output_format=mp3_44100_128`, {
    text: variante.texte,
    model_id: config.modele,
    voice_settings: variante.reglages ?? config.reglages,
  });
  const donnees = await reponse.json();
  mkdirSync(new URL('voix/', ici), { recursive: true });
  writeFileSync(new URL(`voix/${variante.id}.mp3`, ici), Buffer.from(donnees.audio_base64, 'base64'));
  const mots = motsAlignes(donnees.alignment);
  const duree = mots.length ? mots[mots.length - 1].fin : 0;
  writeFileSync(new URL(`voix/${variante.id}.json`, ici), `${JSON.stringify({ variante: variante.id, nomVoix: variante.nomVoix, duree, mots }, null, 1)}\n`);
  console.log(`voix ${variante.id} (${variante.nomVoix}) : ${duree.toFixed(2)} s, ${mots.length} mots`);
}

async function bruitage([nom, texte, duree]) {
  const chemin = new URL(`sons/${nom}.mp3`, ici);
  if (existsSync(chemin) && !process.env.REFAIRE) return;
  const reponse = await appel('/sound-generation', { text: texte, duration_seconds: duree, prompt_influence: 0.6 });
  mkdirSync(new URL('sons/', ici), { recursive: true });
  writeFileSync(chemin, Buffer.from(await reponse.arrayBuffer()));
  console.log(`bruitage ${nom}`);
}

for (const variante of config.variantes) {
  if (!seule || seule === variante.id) await voix(variante);
}
if (!seule) for (const b of config.bruitages) await bruitage(b);
