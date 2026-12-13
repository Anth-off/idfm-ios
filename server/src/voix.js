// Voix naturelles des annonces du guidage : le texte d'une annonce (déjà écrit par l'app, dans sa langue), dit par une
// voix d'OpenAI (modèle gpt-4o-mini-tts), au ton calme d'un guide, ou taquin en français fun. Chaque fichier audio est
// gardé sur le disque du serveur : une même phrase n'est payée qu'une fois, quel que soit le voyageur. Un plafond de
// caractères envoyés à OpenAI par jour protège la facture ; au-delà (ou sans clé), l'app garde la voix de l'iPhone.
//
// Ni le texte des annonces ni la clé ne vont dans le journal. Rien ne relie une annonce à un compte ou à un appareil.
import { createHash } from 'node:crypto';
import { mkdir, readFile, readdir, rename, stat, unlink, writeFile } from 'node:fs/promises';
import { join } from 'node:path';

export const VOICE_LANGUAGES = ['fr', 'en', 'es', 'de', 'it'];
export const VOICE_STYLES = ['normal', 'fun'];
export const TEXT_MAX = 400;
export const MODEL = 'gpt-4o-mini-tts';

/**
 * Les voix proposées dans l'app (une voix de femme, une voix d'homme) : les plus naturelles d'OpenAI, puis une voix
 * de secours si OpenAI refuse la première pour ce modèle.
 */
export const VOICES = {
  femme: ['marin', 'coral'],
  homme: ['cedar', 'ash'],
};

// L'accent : celui du pays de la langue de l'app (anglais britannique, espagnol d'Espagne…), comme les voix de l'iPhone.
const ACCENTS = {
  fr: 'Speak French with a natural native accent from Paris, France.',
  en: 'Speak British English with a natural native accent from London.',
  es: 'Speak Spanish from Spain (Castilian) with a natural native accent.',
  de: 'Speak standard German (Hochdeutsch) with a natural native accent from Germany.',
  it: 'Speak standard Italian with a natural native accent from Italy.',
};

const TONES = {
  normal: 'You are the voice of a public transport navigation app in the Paris region. Calm, warm and clear, at a '
    + 'slightly brisk pace, like a friendly human guide. Pronounce station and line names carefully.',
  fun: 'You are the cheeky voice of a public transport navigation app in the Paris region, like a Parisian friend '
    + 'who teases you. Playful, expressive and warm, with comic timing on the jokes and the teasing nicknames, and a '
    + 'hint of mock exasperation when the traveller is late. Always natural and easy to understand, never shouting, '
    + 'never robotic. Pronounce station and line names carefully.',
};

/** Les consignes de diction données à OpenAI : l'accent de la langue, puis le ton (taquin seulement en français). */
export function instructions(lang, style) {
  return `${ACCENTS[lang] ?? ACCENTS.fr} ${TONES[lang === 'fr' && style === 'fun' ? 'fun' : 'normal']}`;
}

/**
 * Une demande d'annonce lisible : { text, lang, style, voice }, ou null. Le texte garde ses espaces simples et sa
 * ponctuation (elle donne le rythme), sans caractères de contrôle, au plus 400 caractères.
 */
export function voiceRequest(body) {
  if (typeof body?.text !== 'string') return null;
  const text = body.text.replace(/[\u0000-\u001f\u007f]+/g, ' ').replace(/\s+/g, ' ').trim();
  if (!text || [...text].length > TEXT_MAX) return null;
  const lang = typeof body.lang === 'string' ? body.lang.trim().toLowerCase().slice(0, 2) : 'fr';
  if (!VOICE_LANGUAGES.includes(lang)) return null;
  const style = VOICE_STYLES.includes(body.style) ? body.style : 'normal';
  const voice = Object.hasOwn(VOICES, body.voice ?? '') ? body.voice : 'femme';
  return { text, lang, style: lang === 'fr' ? style : 'normal', voice };
}

/** Le nom du fichier d'une annonce : même texte, même langue, même ton et même voix, même fichier. */
export function voiceKey({ text, lang, style, voice }) {
  return createHash('sha256').update(`${MODEL}|${voice}|${style}|${lang}|${text}`).digest('hex');
}

/** Le jour à Paris (« 2026-12-13 ») : le plafond repart chaque nuit à minuit. */
function parisDay(ms) {
  return new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit' }).format(ms);
}

export class VoiceError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

export class Voices {
  /**
   * @param {object} options
   * @param {string|null} options.apiKey clé API OpenAI (sans clé : pas de voix naturelles)
   * @param {string} options.dir dossier des fichiers audio (et du compteur du jour)
   * @param {number} [options.dailyChars] caractères envoyés à OpenAI par jour, au plus
   * @param {number} [options.maxBytes] taille du dossier, au plus (les plus anciens fichiers partent d'abord)
   */
  constructor({ apiKey, dir, dailyChars = 50_000, maxBytes = 300 * 1024 * 1024, fetch = globalThis.fetch, now = () => Date.now(), log = () => {} }) {
    this.apiKey = apiKey || null;
    this.dir = dir;
    this.dailyChars = dailyChars;
    this.maxBytes = maxBytes;
    this.fetch = fetch;
    this.now = now;
    this.log = log;
    this.pending = new Map();
    this.refused = new Set();
    this.usage = { day: null, chars: 0 };
    this.stats = { generated: 0, cached: 0, failed: 0 };
    this.bytes = null;
    this.ready = null;
  }

  get configured() {
    return Boolean(this.apiKey);
  }

  /** Le plafond du jour est-il atteint ? */
  get exhausted() {
    return this.usage.day === parisDay(this.now()) && this.usage.chars >= this.dailyChars;
  }

  /** Le dossier, la taille déjà occupée et le compteur du jour (relu après un redémarrage). */
  async prepare() {
    this.ready ??= (async () => {
      await mkdir(this.dir, { recursive: true });
      try {
        const saved = JSON.parse(await readFile(join(this.dir, 'usage.json'), 'utf8'));
        if (saved?.day === parisDay(this.now()) && Number.isFinite(saved.chars)) this.usage = { day: saved.day, chars: saved.chars };
      } catch {
        // Pas encore de compteur : on part de zéro.
      }
      this.bytes = (await this.files()).reduce((sum, file) => sum + file.size, 0);
    })();
    return this.ready;
  }

  async files() {
    const names = (await readdir(this.dir)).filter((name) => name.endsWith('.mp3'));
    const files = [];
    for (const name of names) {
      try {
        const info = await stat(join(this.dir, name));
        files.push({ name, size: info.size, time: info.mtimeMs });
      } catch {
        // Effacé entre-temps.
      }
    }
    return files;
  }

  /** Le fichier audio (MP3) d'une annonce : depuis le disque, sinon demandé à OpenAI (une seule fois à la fois). */
  async speak(request) {
    if (!this.configured) throw new VoiceError('not_configured', 'Voix naturelles non configurées');
    await this.prepare();
    const key = voiceKey(request);
    const path = join(this.dir, `${key}.mp3`);
    try {
      const audio = await readFile(path);
      this.stats.cached += 1;
      return { audio, cached: true };
    } catch {
      // Pas encore dite : on la demande.
    }
    if (!this.pending.has(key)) {
      const job = this.generate(request, path).finally(() => this.pending.delete(key));
      this.pending.set(key, job);
    }
    return { audio: await this.pending.get(key), cached: false };
  }

  async generate(request, path) {
    const day = parisDay(this.now());
    if (this.usage.day !== day) this.usage = { day, chars: 0 };
    const length = [...request.text].length;
    if (this.usage.chars + length > this.dailyChars) {
      throw new VoiceError('budget', 'Plafond du jour atteint');
    }
    // Compté avant l'envoi : des demandes simultanées ne dépassent pas le plafond.
    this.usage.chars += length;
    const names = VOICES[request.voice].filter((name, index) => index === VOICES[request.voice].length - 1 || !this.refused.has(name));
    let audio = null;
    for (const name of names) {
      const response = await this.fetch('https://api.openai.com/v1/audio/speech', {
        method: 'POST',
        headers: { authorization: `Bearer ${this.apiKey}`, 'content-type': 'application/json' },
        body: JSON.stringify({ model: MODEL, voice: name, input: request.text, instructions: instructions(request.lang, request.style), response_format: 'mp3' }),
        signal: AbortSignal.timeout(20_000),
      }).catch((error) => ({ ok: false, status: 0, error }));
      if (response.ok) {
        audio = Buffer.from(await response.arrayBuffer());
        break;
      }
      // Une voix refusée pour ce modèle (400 sur le paramètre « voice ») : la voix de secours, et celle-ci n'est plus
      // demandée.
      if (response.status === 400 && name !== names[names.length - 1]) {
        const detail = await response.json?.().catch(() => null);
        if (detail?.error?.param === 'voice' || /voice/i.test(String(detail?.error?.message ?? ''))) {
          this.refused.add(name);
          this.log(`voix : OpenAI refuse la voix « ${name} », voix de secours`);
          continue;
        }
      }
      this.usage.chars -= length;
      this.stats.failed += 1;
      this.log(`voix : OpenAI indisponible (${response.status || response.error?.name || 'réseau'})`);
      throw new VoiceError('upstream', 'Voix naturelle indisponible');
    }
    if (!audio?.length) {
      this.usage.chars -= length;
      this.stats.failed += 1;
      throw new VoiceError('upstream', 'Voix naturelle vide');
    }
    this.stats.generated += 1;
    await this.save(path, audio);
    return audio;
  }

  async save(path, audio) {
    try {
      const temporary = `${path}.${process.pid}.tmp`;
      await writeFile(temporary, audio);
      await rename(temporary, path);
      await writeFile(join(this.dir, 'usage.json'), JSON.stringify(this.usage));
      this.bytes = (this.bytes ?? 0) + audio.length;
      if (this.bytes > this.maxBytes) await this.trim();
    } catch (error) {
      this.log(`voix : fichier non gardé (${error.code ?? error.message})`);
    }
  }

  /** Le dossier trop gros : les fichiers les plus anciens partent, jusqu'aux trois quarts de la taille permise. */
  async trim() {
    const files = (await this.files()).sort((a, b) => a.time - b.time);
    let total = files.reduce((sum, file) => sum + file.size, 0);
    for (const file of files) {
      if (total <= this.maxBytes * 0.75) break;
      try {
        await unlink(join(this.dir, file.name));
        total -= file.size;
      } catch {
        // Déjà effacé.
      }
    }
    this.bytes = total;
  }

  /** Les chiffres de l'heure écoulée, pour le journal (sans aucun texte d'annonce). */
  drainStats() {
    const stats = { ...this.stats, chars: this.usage.chars, dailyChars: this.dailyChars };
    this.stats = { generated: 0, cached: 0, failed: 0 };
    return stats;
  }
}
