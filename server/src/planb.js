// Plan B : quand une ligne d'un trajet habituel est interrompue ou perturbée, l'alerte arrive avec un itinéraire
// qui l'évite, calculé avant de prévenir (Calculateur de PRIM, `forbidden_uris[]`). Peu de requêtes : seulement pour
// une alerte nouvelle, les gares gardées une journée, l'itinéraire dix minutes.
import { journey as mapJourney, worthShowing } from './navitia.js';

const timeFormat = new Intl.DateTimeFormat('fr-FR', { timeZone: 'Europe/Paris', hour: 'numeric', minute: '2-digit', hourCycle: 'h23' });
const navitiaFormat = new Intl.DateTimeFormat('fr-FR', {
  timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23',
});

/** « 9:02 », heure de Paris. */
export function clockText(ms) {
  return timeFormat.format(new Date(ms)).replace(' h ', ':').replace('h', ':');
}

/** La date au format du Calculateur (« 20261130T081200 »), heure de Paris. */
export function navitiaDate(ms) {
  const parts = Object.fromEntries(navitiaFormat.formatToParts(new Date(ms)).map((p) => [p.type, p.value]));
  return `${parts.year}${parts.month}${parts.day}T${parts.hour}${parts.minute}${parts.second}`;
}

/** « RER C puis métro 10, arrivée 9:02 (+8 min) ». */
export function describe(plan, usualDuration = null) {
  const lines = plan.legs.filter((leg) => leg.kind === 'transit' && leg.line).map((leg) => leg.line.name);
  const route = lines.length ? lines.join(' puis ') : 'à pied';
  const minutes = Math.round(plan.duration / 60);
  const extra = usualDuration ? Math.round((plan.duration - usualDuration) / 60) : null;
  return `${route}, arrivée ${clockText(Date.parse(plan.arrival))} (${minutes} min${extra && extra > 0 ? `, +${extra}` : ''})`;
}

export class PlanB {
  /** @param {{ prim: { configured: boolean, get(path: string): Promise<object> }, now?: () => number, log?: (line: string) => void }} options */
  constructor({ prim, now = () => Date.now(), log = () => {} }) {
    this.prim = prim;
    this.now = now;
    this.log = log;
    this.places = new Map();
    this.plans = new Map();
  }

  get configured() {
    return Boolean(this.prim?.configured);
  }

  /** La zone d'arrêt (gare) d'un nom, gardée une journée. */
  async place(name) {
    const key = String(name ?? '').trim().toLowerCase();
    if (!key) return null;
    const cached = this.places.get(key);
    if (cached && this.now() - cached.at < 86_400_000) return cached.id;
    const query = new URLSearchParams({ q: name, count: '1' });
    query.append('type[]', 'stop_area');
    const body = await this.prim.get(`v2/navitia/places?${query}`);
    const id = (body.places ?? []).find((p) => p.embedded_type === 'stop_area')?.id ?? null;
    this.places.set(key, { id, at: this.now() });
    return id;
  }

  /**
   * L'itinéraire de remplacement, de `origin` à `destination` (noms de gares), au départ de `at` (ms), sans les
   * lignes `avoid` (identifiants « line:IDFM:… »). null s'il n'y en a pas.
   * @returns {Promise<{ summary: string, departure: string, arrival: string, lines: string[] }|null>}
   */
  async compute({ origin, destination, avoid = [], at = this.now(), usualDuration = null }) {
    if (!this.configured || !origin || !destination || !avoid.length) return null;
    const key = `${origin}→${destination}|${[...avoid].sort().join(',')}|${Math.floor(at / 600_000)}`;
    const cached = this.plans.get(key);
    if (cached && this.now() - cached.at < 600_000) return cached.plan;
    let plan = null;
    try {
      const [from, to] = await Promise.all([this.place(origin), this.place(destination)]);
      if (from && to) {
        const query = new URLSearchParams({
          from, to, datetime: navitiaDate(at), datetime_represents: 'departure', count: '3', data_freshness: 'realtime',
        });
        for (const line of avoid.slice(0, 5)) query.append('forbidden_uris[]', line);
        const body = await this.prim.get(`v2/navitia/journeys?${query}`);
        const best = (body.journeys ?? []).map(mapJourney).filter(Boolean).filter(worthShowing)
          .filter((j) => j.legs.some((leg) => leg.kind === 'transit'))
          .filter((j) => !j.legs.some((leg) => leg.line?.id && avoid.includes(leg.line.id)))
          .sort((a, b) => Date.parse(a.arrival) - Date.parse(b.arrival))[0];
        if (best) {
          plan = {
            summary: describe(best, usualDuration),
            departure: best.departure,
            arrival: best.arrival,
            lines: best.legs.filter((leg) => leg.kind === 'transit' && leg.line).map((leg) => leg.line.name),
          };
        }
      }
    } catch (error) {
      this.log(`plan B indisponible (${error.message})`);
    }
    this.plans.set(key, { plan, at: this.now() });
    if (this.plans.size > 500) this.plans.delete(this.plans.keys().next().value);
    return plan;
  }
}
