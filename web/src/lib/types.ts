// Le modèle de l'app web : celui que renvoie l'API du serveur (server/src/navitia.js), avec des dates
// en millisecondes pour les calculs du guidage (comme les Date de LigneCore côté iPhone).

export type Mode = 'metro' | 'rer' | 'tram' | 'bus' | 'train' | 'cable' | 'other';
export type PlaceKind = 'stopArea' | 'stopPoint' | 'address' | 'poi' | 'city' | 'other' | 'position';
export type LegKind = 'walk' | 'transit' | 'transfer' | 'wait';
/** [latitude, longitude] */
export type LatLon = [number, number];

export interface Line {
  id: string | null;
  code: string;
  mode: Mode;
  modeName: string;
  color: string;
  textColor: string;
  direction: string;
  headsign?: string | null;
  network?: string | null;
  name: string;
}

export interface Place {
  id: string;
  name: string;
  label: string;
  kind: PlaceKind;
  lat: number | null;
  lon: number | null;
}

export interface Stop {
  id: string;
  name: string;
  lat: number | null;
  lon: number | null;
  arrival: number;
  departure: number;
  baseArrival: number | null;
  baseDeparture: number | null;
}

export interface Leg {
  id: string;
  kind: LegKind;
  departure: number;
  arrival: number;
  from: Place | null;
  to: Place | null;
  line: Line | null;
  stops: Stop[];
  path: LatLon[];
  instructions: string[];
  realtime: boolean;
  vehicleJourneyId: string | null;
  tripName: string | null;
}

export interface Journey {
  id: string;
  departure: number;
  arrival: number;
  transfers: number;
  walking: number;
  fareCents: number | null;
  status: string | null;
  co2: number | null;
  legs: Leg[];
}

export interface Departure {
  time: number;
  baseTime: number | null;
  direction: string;
  line: Line;
  stopPointId: string | null;
  stopName: string | null;
  realtime: boolean;
  vehicleJourneyId: string | null;
  tripName: string | null;
  platform: string | null;
  mission: string | null;
}

export type TrafficLevel = 'normal' | 'disrupted' | 'blocked';

export interface LineStatus {
  line: Line;
  level: TrafficLevel;
  messages: string[];
}

// --- Petits calculs sur le modèle (comme les extensions de Domain.swift) -----------------------------

export const duration = (x: { departure: number; arrival: number }) => (x.arrival - x.departure) / 1000;
export const transitLegs = (j: Journey) => j.legs.filter((l) => l.kind === 'transit');
export const lines = (j: Journey) => transitLegs(j).map((l) => l.line).filter((l): l is Line => Boolean(l));
/** Sections visibles : on retire les marches de moins de 30 s. */
export const meaningfulLegs = (j: Journey) => j.legs.filter((l) => l.kind === 'transit' || duration(l) >= 30);
export const origin = (j: Journey) => j.legs[0]?.from ?? null;
export const destination = (j: Journey) => j.legs.at(-1)?.to ?? null;
export const boardingStop = (l: Leg) => l.stops[0] ?? null;
export const alightingStop = (l: Leg) => l.stops.at(-1) ?? null;
export const coordinate = (x: { lat: number | null; lon: number | null } | null | undefined): LatLon | null =>
  x && x.lat !== null && x.lon !== null ? [x.lat, x.lon] : null;

/** Direction sans la commune entre parenthèses : « Pont de Sèvres ». */
export function shortDirection(direction: string): string {
  const cut = direction.indexOf(' (');
  return cut >= 0 ? direction.slice(0, cut) : direction;
}

/** Le métro, le RER, les trains et les navettes passent souvent : on prend la rame qui vient. */
export const isFrequent = (mode: Mode) => mode === 'metro' || mode === 'tram' || mode === 'cable' || mode === 'other';

/** Longueur du quai (m) : un RER de 225 m dépasse largement le point de la gare. */
export function platformLength(mode: Mode): number {
  switch (mode) {
    case 'rer': case 'train': return 225;
    case 'metro': return 90;
    case 'tram': return 45;
    case 'cable': return 20;
    default: return 12;
  }
}

export const atStopTolerance = (mode: Mode) => platformLength(mode) / 2 + 25;

/** Accélération et freinage typiques (m/s²). */
export function typicalAcceleration(mode: Mode): number {
  switch (mode) {
    case 'metro': return 1.0;
    case 'rer': case 'train': return 0.7;
    case 'tram': case 'bus': return 0.9;
    case 'cable': return 0.5;
    default: return 0.8;
  }
}

/** « Quai » pour le métro et le RER, « Arrêt » pour le bus et le tram. */
export const stopNoun = (mode: Mode) => (mode === 'bus' || mode === 'tram' ? 'Arrêt' : 'Quai');

export function arrivedLabel(mode: Mode): string {
  switch (mode) {
    case 'bus': case 'tram': return "Vous êtes à l'arrêt";
    case 'rer': case 'train': return 'Vous êtes à la gare';
    default: return 'Vous êtes à la station';
  }
}

// --- Dates : l'API envoie des chaînes ISO, l'app calcule en millisecondes ------------------------

// eslint-disable-next-line @typescript-eslint/no-explicit-any
type Json = any;

const ms = (value: unknown): number => (typeof value === 'number' ? value : Date.parse(String(value)));
const msOrNull = (value: unknown): number | null => (value === null || value === undefined ? null : ms(value));

export function hydrateStop(s: Json): Stop {
  return { ...s, arrival: ms(s.arrival), departure: ms(s.departure), baseArrival: msOrNull(s.baseArrival), baseDeparture: msOrNull(s.baseDeparture) };
}

export function hydrateLeg(l: Json): Leg {
  return { ...l, departure: ms(l.departure), arrival: ms(l.arrival), stops: (l.stops ?? []).map(hydrateStop) };
}

export function hydrateJourney(j: Json): Journey {
  return { ...j, departure: ms(j.departure), arrival: ms(j.arrival), legs: (j.legs ?? []).map(hydrateLeg) };
}

export function hydrateDeparture(d: Json): Departure {
  return { ...d, time: ms(d.time), baseTime: msOrNull(d.baseTime) };
}

/** Décale tout un trajet (démo : le trajet enregistré, recalé sur l'heure actuelle). */
export function shiftJourney(j: Journey, delta: number): Journey {
  const stop = (s: Stop): Stop => ({
    ...s, arrival: s.arrival + delta, departure: s.departure + delta,
    baseArrival: s.baseArrival === null ? null : s.baseArrival + delta,
    baseDeparture: s.baseDeparture === null ? null : s.baseDeparture + delta,
  });
  return {
    ...j, departure: j.departure + delta, arrival: j.arrival + delta,
    legs: j.legs.map((l) => ({ ...l, departure: l.departure + delta, arrival: l.arrival + delta, stops: l.stops.map(stop) })),
  };
}
