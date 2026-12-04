// Accès aux données : l'API du serveur (données PRIM nettoyées), ou la démo hors ligne (un vrai trajet
// enregistré, recalé sur l'heure actuelle) quand le serveur n'a pas d'accès PRIM ou qu'on veut essayer.
import demoData from './demo-journeys.json';
import {
  hydrateDeparture, hydrateJourney, shiftJourney, transitLegs, shortDirection,
  type Departure, type Journey, type Line, type LineStatus, type Mode, type Place,
} from './types.ts';
import type { LineTraffic, TrafficFeed } from './traffic.ts';

export interface JourneyRequest {
  from: Place;
  to: Place;
  /** Heure choisie (ms), ou null pour « maintenant ». */
  at: number | null;
  mode: 'departure' | 'arrival';
  wheelchair: boolean;
}

export interface ShareCreated {
  id: string;
  editKey: string;
  url: string;
}

export interface Service {
  readonly live: boolean;
  places(query: string, near?: [number, number] | null): Promise<Place[]>;
  journeys(request: JourneyRequest): Promise<Journey[]>;
  departures(stop: string, line?: string | null, count?: number): Promise<Departure[]>;
  arrivals(stop: string, line: string, count?: number): Promise<Departure[]>;
  traffic(): Promise<LineStatus[]>;
  /** L'info trafic de toutes les lignes, bus compris (null en démo). */
  trafficFeed(): Promise<TrafficFeed | null>;
  /** Le détail d'une ligne : ses perturbations en cours, à venir, et ses informations. */
  lineTraffic(id: string): Promise<LineTraffic>;
  createShare(snapshot: unknown): Promise<ShareCreated>;
  updateShare(id: string, key: string, snapshot: unknown): Promise<void>;
  stopShare(id: string, key: string): Promise<void>;
}

export class ApiError extends Error {
  code: string;
  status: number;
  constructor(code: string, message: string, status = 0) {
    super(message);
    this.code = code;
    this.status = status;
  }
}

/** Valeur `from`/`to` pour l'API : un identifiant d'arrêt ou de lieu, sinon « lat,lon ». */
export function placeParam(place: Place): string {
  if (/^(stop_area|stop_point|poi|admin):/.test(place.id)) return place.id;
  if (place.lat !== null && place.lon !== null) return `${place.lat.toFixed(6)},${place.lon.toFixed(6)}`;
  return place.id;
}

async function request<T>(path: string, init?: RequestInit): Promise<T> {
  let response: Response;
  try {
    response = await fetch(path, { ...init, headers: { accept: 'application/json', ...(init?.headers ?? {}) } });
  } catch {
    throw new ApiError('network', 'Pas de connexion. Vérifiez le réseau et réessayez.');
  }
  const body = await response.json().catch(() => null);
  if (!response.ok) {
    const error = body?.error;
    throw new ApiError(error?.code ?? 'server', error?.message ?? `Le service a répondu ${response.status}. Réessayez plus tard.`, response.status);
  }
  return body as T;
}

export class LiveService implements Service {
  readonly live = true;

  async places(query: string, near?: [number, number] | null) {
    const params = new URLSearchParams({ q: query });
    if (near) params.set('near', `${near[0].toFixed(5)},${near[1].toFixed(5)}`);
    return (await request<{ places: Place[] }>(`/api/places?${params}`)).places;
  }

  async journeys(r: JourneyRequest) {
    const params = new URLSearchParams({ from: placeParam(r.from), to: placeParam(r.to), mode: r.mode });
    if (r.at !== null) params.set('at', new Date(r.at).toISOString());
    if (r.wheelchair) params.set('wheelchair', '1');
    const body = await request<{ journeys: unknown[]; error: string | null }>(`/api/journeys?${params}`);
    return body.journeys.map(hydrateJourney);
  }

  async departures(stop: string, line?: string | null, count = 6) {
    const params = new URLSearchParams({ stop, count: String(count) });
    if (line) params.set('line', line);
    return (await request<{ departures: unknown[] }>(`/api/departures?${params}`)).departures.map(hydrateDeparture);
  }

  async arrivals(stop: string, line: string, count = 6) {
    const params = new URLSearchParams({ stop, line, count: String(count) });
    return (await request<{ arrivals: unknown[] }>(`/api/arrivals?${params}`)).arrivals.map(hydrateDeparture);
  }

  async traffic() {
    return (await request<{ lines: LineStatus[] }>('/api/traffic')).lines;
  }

  async trafficFeed() {
    return request<TrafficFeed>('/v1/traffic');
  }

  async lineTraffic(id: string) {
    return request<LineTraffic>(`/v1/traffic/line?${new URLSearchParams({ id })}`);
  }

  async createShare(snapshot: unknown) {
    return request<ShareCreated>('/api/share', {
      method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(snapshot),
    });
  }

  async updateShare(id: string, key: string, snapshot: unknown) {
    await request(`/share/${encodeURIComponent(id)}`, {
      method: 'PUT', headers: { 'content-type': 'application/json', 'x-share-key': key }, body: JSON.stringify(snapshot),
    });
  }

  async stopShare(id: string, key: string) {
    await fetch(`/share/${encodeURIComponent(id)}`, { method: 'DELETE', headers: { 'x-share-key': key } }).catch(() => undefined);
  }
}

// --- Démo -----------------------------------------------------------------------------------------

export const OBERKAMPF: Place = {
  id: 'stop_area:IDFM:71803', name: 'Oberkampf', label: 'Oberkampf (Paris)', kind: 'stopArea', lat: 48.864228, lon: 2.369553,
};
export const LA_DEFENSE: Place = {
  id: '2.238400;48.892400', name: 'La Défense · Grande Arche', label: '14 Place Carpeaux (Puteaux)', kind: 'address', lat: 48.8924, lon: 2.2384,
};

const CATALOG: Place[] = [
  OBERKAMPF,
  LA_DEFENSE,
  { id: '2.347000;48.858000', name: 'Châtelet', label: 'Châtelet (Paris)', kind: 'stopArea', lat: 48.858, lon: 2.347 },
  { id: '2.374400;48.844300', name: 'Gare de Lyon', label: 'Gare de Lyon (Paris)', kind: 'stopArea', lat: 48.8443, lon: 2.3744 },
  { id: '2.363600;48.867400', name: 'République', label: 'République (Paris)', kind: 'stopArea', lat: 48.8674, lon: 2.3636 },
  { id: '2.368718;48.863135', name: '12 Rue Oberkampf', label: '12 Rue Oberkampf (Paris)', kind: 'address', lat: 48.863135, lon: 2.368718 },
];

const fold = (text: string) => text.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase();
const wait = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

function statusLine(code: string, color: string, textColor: string, mode: Mode): Line {
  return { id: null, code, mode, modeName: mode === 'metro' ? 'Métro' : 'RER', color, textColor, direction: '', name: mode === 'metro' ? `Métro ${code}` : `RER ${code}` };
}

export class DemoService implements Service {
  readonly live = false;
  private recorded = (demoData.journeys as unknown[]).map(hydrateJourney);
  private now: () => number;

  constructor(now: () => number = () => Date.now()) {
    this.now = now;
  }

  async places(query: string) {
    const needle = fold(query.trim());
    if (needle.length < 2) return [];
    await wait(120);
    return CATALOG.filter((p) => fold(p.label).includes(needle) || fold(p.name).includes(needle));
  }

  /** Toujours les itinéraires enregistrés, décalés pour partir dans 2 minutes (ou à l'heure choisie). */
  async journeys(r: JourneyRequest) {
    await wait(450);
    const first = this.recorded[0];
    if (!first) return [];
    let start = (r.at ?? this.now()) + 120_000;
    if (r.mode === 'arrival' && r.at !== null) start = r.at - (first.arrival - first.departure);
    return this.recorded.map((j) => shiftJourney(j, start - first.departure));
  }

  /** Passages fictifs toutes les 4 minutes sur la ligne demandée. */
  async departures(stop: string, line?: string | null, count = 6) {
    await wait(200);
    const legs = this.recorded.flatMap(transitLegs);
    const leg = legs.find((l) => l.stops[0]?.id === stop) ?? legs.find((l) => l.line?.id === line) ?? (stop.startsWith('stop_area:') ? legs[0] : undefined);
    if (!leg?.line) return [];
    const base = this.now() + 90_000;
    const branches = leg.line.mode === 'rer' ? ['Saint-Germain-en-Laye', 'Cergy-le-Haut', 'Poissy'] : [shortDirection(leg.line.direction)];
    return Array.from({ length: count }, (_, i): Departure => ({
      time: base + i * 240_000, baseTime: null, direction: branches[i % branches.length], line: leg.line as Line,
      stopPointId: stop, stopName: leg.stops[0]?.name ?? null, realtime: i < 2, vehicleJourneyId: null, tripName: null, platform: null, mission: null,
    }));
  }

  async arrivals() {
    return [];
  }

  async traffic(): Promise<LineStatus[]> {
    await wait(250);
    const metro: [string, string, string][] = [
      ['1', 'FFBE00', '000000'], ['2', '0055C8', 'FFFFFF'], ['3', '6E6E00', 'FFFFFF'], ['3B', '82C8E6', '000000'],
      ['4', 'A0006E', 'FFFFFF'], ['5', 'FF5A00', '000000'], ['6', '82DC73', '000000'], ['7', 'FF82B4', '000000'],
      ['7B', '82DC73', '000000'], ['8', 'D282BE', '000000'], ['9', 'D2D200', '000000'], ['10', 'DC9600', '000000'],
      ['11', '6E491E', 'FFFFFF'], ['12', '00643C', 'FFFFFF'], ['13', '82C8E6', '000000'], ['14', '640082', 'FFFFFF'],
    ];
    const rer: [string, string, string][] = [
      ['A', 'FF1400', 'FFFFFF'], ['B', '3C91DC', 'FFFFFF'], ['C', 'FFBE00', '000000'], ['D', '00643C', 'FFFFFF'], ['E', 'A0006E', 'FFFFFF'],
    ];
    return [
      ...metro.map(([c, bg, fg]) => ({ line: statusLine(c, bg, fg, 'metro'), level: 'normal' as const, messages: [] })),
      ...rer.map(([c, bg, fg]) => ({
        line: statusLine(c, bg, fg, 'rer'),
        level: c === 'A' ? 'disrupted' as const : 'normal' as const,
        messages: c === 'A' ? ['Exemple de message : ralentissements entre Nation et Auber.'] : [],
      })),
    ];
  }

  // Comme sur l'iPhone, la démo n'a pas l'info trafic de toutes les lignes : seulement l'état des lignes ci-dessus.
  async trafficFeed(): Promise<TrafficFeed | null> {
    return null;
  }

  async lineTraffic(): Promise<LineTraffic> {
    return { updatedAt: null, line: null, disruptions: [] };
  }

  async createShare(): Promise<ShareCreated> {
    throw new ApiError('demo', "Le partage en direct n'est pas disponible en démo.");
  }

  async updateShare() {}

  async stopShare() {}
}
