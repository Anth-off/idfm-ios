/**
 * Le temps qu'il fait à Paris, pour la carte en relief de l'app : pluie, neige ou brume, et leur intensité (0 à 1).
 * D'après Open-Meteo (sans clé), demandé au plus toutes les 10 minutes quel que soit le nombre d'utilisateurs :
 * l'app n'envoie pas sa position, c'est le temps de Paris pour tous.
 */

const ADRESSE = 'https://api.open-meteo.com/v1/forecast?latitude=48.8566&longitude=2.3522'
  + '&current=weather_code,precipitation,temperature_2m,visibility&timezone=Europe%2FParis';
const DUREE = 10 * 60_000;
/** Sans réponse d'Open-Meteo, l'ancienne valeur sert encore une heure. */
const SECOURS = 60 * 60_000;

/** Codes météo de l'OMM (WMO 4677, comme Open-Meteo) : le genre de temps et son intensité. */
const CODES = new Map([
  [45, ['fog', 0.7]], [48, ['fog', 0.85]],
  [51, ['rain', 0.2]], [53, ['rain', 0.3]], [55, ['rain', 0.45]], [56, ['rain', 0.3]], [57, ['rain', 0.45]],
  [61, ['rain', 0.35]], [63, ['rain', 0.6]], [65, ['rain', 0.9]], [66, ['rain', 0.5]], [67, ['rain', 0.85]],
  [71, ['snow', 0.35]], [73, ['snow', 0.6]], [75, ['snow', 0.9]], [77, ['snow', 0.3]],
  [80, ['rain', 0.4]], [81, ['rain', 0.65]], [82, ['rain', 1]],
  [85, ['snow', 0.45]], [86, ['snow', 0.85]],
  [95, ['rain', 0.85]], [96, ['rain', 1]], [99, ['rain', 1]],
]);

/**
 * Le temps à montrer d'après le code de l'OMM, la pluie de l'heure (mm) et la visibilité (m).
 * @returns {{ kind: 'clear'|'rain'|'snow'|'fog', intensity: number }}
 */
export function weatherFromCode(code, precipitation = 0, visibility = null) {
  const known = CODES.get(Number(code));
  if (known) {
    const [kind, base] = known;
    // Brouillard : plus épais quand on voit moins loin.
    if (kind === 'fog' && Number.isFinite(visibility)) {
      return { kind, intensity: visibility < 200 ? 1 : visibility < 1000 ? 0.75 : 0.45 };
    }
    return { kind, intensity: base };
  }
  // Ciel clair ou nuageux, mais de la pluie relevée : une averse que le code n'a pas encore vue.
  if (Number(precipitation) > 0.1) return { kind: 'rain', intensity: Math.min(1, Math.max(0.2, precipitation / 4)) };
  return { kind: 'clear', intensity: 0 };
}

export class Weather {
  /** @param {{ fetch?: typeof fetch, now?: () => number, log?: (...args: any[]) => void }} [options] */
  constructor({ fetch = globalThis.fetch, now = () => Date.now(), log = () => {} } = {}) {
    this.fetch = fetch;
    this.now = now;
    this.log = log;
    this.cache = null;
    this.pending = null;
  }

  /** Le temps du moment (gardé 10 minutes ; une seule demande à la fois). */
  async current() {
    const now = this.now();
    if (this.cache && now - this.cache.at < DUREE) return this.cache.value;
    this.pending ??= this.load().finally(() => { this.pending = null; });
    return this.pending;
  }

  async load() {
    const now = this.now();
    try {
      const response = await this.fetch(ADRESSE, { headers: { accept: 'application/json' }, signal: AbortSignal.timeout(8000) });
      if (!response.ok) throw new Error(`Open-Meteo : HTTP ${response.status}`);
      const current = (await response.json())?.current ?? {};
      const value = {
        ...weatherFromCode(current.weather_code, current.precipitation, current.visibility),
        code: Number.isFinite(current.weather_code) ? current.weather_code : null,
        temperature: Number.isFinite(current.temperature_2m) ? current.temperature_2m : null,
        at: Math.round(now / 1000),
      };
      this.cache = { at: now, value };
      return value;
    } catch (error) {
      this.log(`Météo indisponible : ${error.message}`);
      if (this.cache && now - this.cache.at < SECOURS) return this.cache.value;
      return { kind: 'clear', intensity: 0, code: null, temperature: null, at: Math.round(now / 1000) };
    }
  }
}
