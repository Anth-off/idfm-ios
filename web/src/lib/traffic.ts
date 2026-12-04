// L'info trafic de toutes les lignes, bus compris (serveur, « GET /v1/traffic » et « /v1/traffic/line ») : les
// mêmes règles que TrafficFeed.swift côté iPhone (recherche, ce qui arrive en ce moment, textes des perturbations).
import * as F from './format.ts';
import type { Line, LineStatus, Mode, TrafficLevel } from './types.ts';

/** Une ligne de l'info trafic : son état maintenant, et combien de perturbations sont en cours ou à venir. */
export interface TrafficLine {
  id: string;
  code: string;
  mode: Mode;
  modeName: string;
  /** Couleurs officielles (sans #), null tant que le serveur ne les connaît pas. */
  color: string | null;
  textColor: string | null;
  /** Toute la ligne : interrompue, perturbée, ou normale. */
  level: TrafficLevel;
  /** Des travaux (ou une déviation pour travaux) plutôt qu'un incident. */
  works: boolean;
  /** Début de la perturbation en cours de toute la ligne (ISO 8601). */
  since: string | null;
  /** Des arrêts ne sont pas desservis en ce moment, la ligne roule. */
  partial: boolean;
  /** Le titre de la perturbation la plus grave en cours, sans le nom de la ligne. */
  title: string | null;
  active: number;
  upcoming: number;
  infos: number;
}

export interface TrafficFeed {
  updatedAt: string | null;
  lines: TrafficLine[];
}

export interface TrafficPeriod {
  begin: string;
  end: string;
}

/** Une perturbation telle que l'annonce Île-de-France Mobilités (la même que sur les comptes des lignes). */
export interface TrafficDisruption {
  id: string;
  level: 'blocked' | 'disrupted' | 'info';
  cause: 'works' | 'disruption' | 'information';
  /** Sans le nom de la ligne (« Incident technique - Trafic perturbé »). */
  title: string;
  fullTitle: string;
  message: string;
  active: boolean;
  /** Toute la ligne ; sinon seulement les arrêts nommés. */
  wholeLine: boolean;
  stops: string[];
  /** La période en cours puis les suivantes (huit au plus). */
  periods: TrafficPeriod[];
  periodCount: number;
  updatedAt: string | null;
}

/** Le détail d'une ligne ; line est null quand rien ne la concerne (elle roule normalement). */
export interface LineTraffic {
  updatedAt: string | null;
  line: TrafficLine | null;
  disruptions: TrafficDisruption[];
}

export type Tone = 'live' | 'warning' | 'blocked' | 'muted';

const DAY = 86_400_000;
const GRAVITY: Record<TrafficLevel, number> = { normal: 0, disrupted: 1, blocked: 2 };
const MODE_ORDER: Mode[] = ['metro', 'rer', 'train', 'tram', 'cable', 'bus', 'other'];
const collator = new Intl.Collator('fr', { numeric: true, sensitivity: 'base' });
const MODES: Mode[] = ['metro', 'rer', 'tram', 'bus', 'train', 'cable', 'other'];

export const isMode = (value: unknown): value is Mode => MODES.includes(value as Mode);

// --- Recherche ------------------------------------------------------------------------------------

/** Sans accents ni majuscules, tirets en espaces : « Métro 7-bis » → « metro 7 bis ». */
export function fold(text: string): string {
  return text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase().replace(/-/g, ' ').split(/\s+/).filter(Boolean).join(' ');
}

export const sameCode = (a: string, b: string) => fold(a) === fold(b);

function modeNamed(word: string): Mode | null {
  switch (word) {
    case 'metro': case 'm': return 'metro';
    case 'rer': return 'rer';
    case 'tram': case 'tramway': return 'tram';
    case 'bus': case 'noctilien': return 'bus';
    default: return null;
  }
}

/**
 * Ce numéro de ligne répond-il à la recherche (« 75 », « bus 75 », « N151 », « RER B », « T3a ») ? 0 : exactement ;
 * 1 : il commence par ; null : non (ou un autre mode que celui demandé, « bus 13 » pour le métro 13).
 */
export function match(code: string, mode: Mode, query: string): number | null {
  const words = fold(query).split(' ').filter(Boolean);
  const wanted = words.at(-1);
  if (!wanted) return null;
  const asked = words.slice(0, -1).map(modeNamed).find((m) => m !== null);
  if (asked && asked !== mode) return null;
  if (sameCode(code, wanted)) return 0;
  return fold(code).startsWith(wanted) ? 1 : null;
}

const modeRank = (mode: Mode) => {
  const index = MODE_ORDER.indexOf(mode);
  return index < 0 ? 99 : index;
};

/** Les plus graves d'abord ; un incident avant des travaux ; métro, RER, train, tram, puis bus ; par numéro. */
export function worstFirst(a: TrafficLine, b: TrafficLine): number {
  if (a.level !== b.level) return GRAVITY[b.level] - GRAVITY[a.level];
  if (a.works !== b.works) return a.works ? 1 : -1;
  if (a.mode !== b.mode) return modeRank(a.mode) - modeRank(b.mode);
  if (a.partial !== b.partial) return a.partial ? -1 : 1;
  return collator.compare(a.code, b.code);
}

/** Les lignes de l'info trafic dont le numéro répond : le numéro exact d'abord (« 7 » avant « 70 »), puis les plus graves. */
export function search(feed: TrafficFeed, query: string): TrafficLine[] {
  return feed.lines
    .map((line) => ({ line, rank: match(line.code, line.mode, query) }))
    .filter((x): x is { line: TrafficLine; rank: number } => x.rank !== null)
    .sort((a, b) => (a.rank !== b.rank ? a.rank - b.rank : worstFirst(a.line, b.line)))
    .map((x) => x.line);
}

type LineKey = Pick<Line, 'id' | 'code' | 'mode'>;

/** Même ligne : même identifiant, ou même numéro et même mode (pas pour les bus : plusieurs réseaux ont leur ligne 1). */
export function sameLine(a: LineKey, b: LineKey): boolean {
  if (a.id && b.id && a.id === b.id) return true;
  return a.mode === b.mode && a.mode !== 'bus' && a.mode !== 'other' && a.code !== '' && sameCode(a.code, b.code);
}

/** La ligne de l'info trafic qui correspond : même identifiant, ou (métro, RER, train, tram) même numéro. */
export function lineFor(feed: TrafficFeed | null, line: LineKey): TrafficLine | null {
  if (!feed) return null;
  if (line.id) {
    const found = feed.lines.find((l) => l.id === line.id);
    if (found) return found;
  }
  if (line.mode === 'bus' || line.mode === 'other' || !line.code) return null;
  return feed.lines.find((l) => l.mode === line.mode && sameCode(l.code, line.code)) ?? null;
}

/**
 * Les lignes qui répondent à la recherche : celles de l'état officiel (métro, RER, train, tram, même quand elles
 * roulent normalement), puis celles de l'info trafic (bus compris).
 */
export function searchLines(statuses: LineStatus[], feed: TrafficFeed | null, query: string, limit = 30): Line[] {
  const lines = statuses
    .map((status) => ({ line: status.line, rank: match(status.line.code, status.line.mode, query) }))
    .filter((x): x is { line: Line; rank: number } => x.rank !== null)
    .sort((a, b) => a.rank - b.rank)
    .map((x) => x.line);
  for (const found of feed ? search(feed, query) : []) {
    if (!lines.some((line) => sameLine(line, found))) lines.push(asLine(found));
  }
  return lines.slice(0, limit);
}

// --- Une ligne ------------------------------------------------------------------------------------

const words = (text: string) => new Set(text.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase().split(/[^a-z0-9]+/).filter(Boolean));

/** « Métro 9 », « RER A », « Tram T3a », « Noctilien N01 »… comme displayName du serveur. */
export function displayName({ mode, code, modeName }: { mode: Mode; code: string; modeName: string }): string {
  switch (mode) {
    case 'metro': return `Métro ${code}`;
    case 'rer': return `RER ${code}`;
    case 'tram': return code.toUpperCase().startsWith('T') ? `Tram ${code}` : `Tram T${code}`;
    case 'bus': return /noctilien/i.test(modeName) ? `Noctilien ${code}` : `Bus ${code}`;
    default: {
      const codeWords = words(code);
      const modeWords = words(modeName);
      if (codeWords.size && [...codeWords].every((w) => modeWords.has(w))) return code;
      return `${modeName} ${code}`.trim();
    }
  }
}

/** La ligne à afficher (pastille aux couleurs officielles ; gris tant que le serveur ne les connaît pas). */
export function asLine(t: TrafficLine): Line {
  const line = { id: t.id, code: t.code, mode: t.mode, modeName: t.modeName, color: t.color ?? '8A93A3', textColor: t.textColor ?? 'FFFFFF', direction: '' };
  return { ...line, name: displayName(line) };
}

/** « travaux sur la chaussée » → « Travaux sur la chaussée » (PRIM écrit parfois ses titres sans majuscule). */
export const capitalize = (text: string) => text.charAt(0).toUpperCase() + text.slice(1);

/** Touchée en ce moment : toute la ligne, ou des arrêts. */
export const isAffectedNow = (line: TrafficLine) => line.level !== 'normal' || line.partial;

/** Une nouvelle : la ligne est interrompue, ou un incident (pas des travaux) a commencé il y a moins de deux jours. */
export function isNews(line: TrafficLine, now: number): boolean {
  if (line.level === 'blocked') return true;
  if (line.level !== 'disrupted' || line.works) return false;
  const since = line.since ? Date.parse(line.since) : now;
  return now - since < 2 * DAY;
}

/**
 * Ce qui arrive en ce moment sur les lignes de ces modes : interruptions, et incidents récents (pas les travaux ni
 * les déviations qui durent : ceux-là sont sur la page de la ligne). Les plus graves d'abord.
 */
export function current(feed: TrafficFeed, modes: Mode[], now: number): TrafficLine[] {
  return feed.lines.filter((line) => modes.includes(line.mode) && isNews(line, now)).sort(worstFirst);
}

/** « Trafic interrompu », « Travaux en cours », « Arrêts non desservis », « Perturbation à venir », « Information »… */
export function summary(line: TrafficLine): string {
  switch (line.level) {
    case 'blocked': return 'Trafic interrompu';
    case 'disrupted': return line.works ? 'Travaux en cours' : 'Trafic perturbé';
    default:
      if (line.partial) return 'Arrêts non desservis';
      if (line.upcoming > 0) return line.upcoming > 1 ? `${line.upcoming} perturbations à venir` : 'Perturbation à venir';
      if (line.infos > 0) return 'Information';
      return 'Trafic normal';
  }
}

export const tone = (level: TrafficLevel): Tone => (level === 'blocked' ? 'blocked' : level === 'disrupted' ? 'warning' : 'live');

export interface RowInfo {
  headline: string;
  details: string[];
  tone: Tone;
}

/**
 * L'état officiel, s'il passe avant l'info trafic (sinon null). L'info trafic est relue toutes les deux minutes, met un
 * incident avant des travaux et voit les tronçons et les arrêts ; l'état officiel ne voit que ce qui touche toute la
 * ligne et peut garder de vieux travaux en tête (RER C, le 4 décembre : « Saint-Michel » affiché pendant une panne de
 * signalisation). Il ne passe devant que si l'info trafic ne dit rien de la ligne en ce moment, ou s'il la dit
 * interrompue et pas elle.
 */
export function officialFirst(status: LineStatus | null, found: TrafficLine | null): LineStatus | null {
  if (!status || status.level === 'normal') return null;
  if (!found || !isAffectedNow(found)) return status;
  return status.level === 'blocked' && found.level !== 'blocked' ? status : null;
}

/** Ce qu'une ligne affiche (onglet Trafic, recherche) : l'info trafic d'abord, l'état officiel sinon. */
export function describe(line: LineKey, status: LineStatus | null, feed: TrafficFeed | null): RowInfo {
  return describeLine(status, lineFor(feed, line));
}

/** Pareil, avec la ligne de l'info trafic déjà trouvée (la page d'une ligne a la sienne, plus fraîche). */
export function describeLine(status: LineStatus | null, found: TrafficLine | null): RowInfo {
  const official = officialFirst(status, found);
  if (official) {
    return { headline: official.level === 'blocked' ? 'Trafic interrompu' : 'Trafic perturbé', details: official.messages, tone: tone(official.level) };
  }
  if (found) {
    const details = found.title ? [capitalize(found.title)] : [];
    if (found.level !== 'normal') return { headline: summary(found), details, tone: found.works ? 'warning' : tone(found.level) };
    if (found.partial) return { headline: summary(found), details, tone: 'warning' };
    if (found.upcoming > 0) return { headline: 'Trafic normal', details: [summary(found)], tone: 'live' };
  }
  return { headline: 'Trafic normal', details: status?.messages ?? [], tone: 'live' };
}

/** Le niveau d'une ligne, avec la même priorité : des arrêts fermés seulement, ce n'est pas une ligne perturbée. */
export function levelOf(line: LineKey, status: LineStatus | null, feed: TrafficFeed | null): TrafficLevel {
  const found = lineFor(feed, line);
  const official = officialFirst(status, found);
  if (official) return official.level;
  return found && isAffectedNow(found) ? found.level : 'normal';
}

/** Les lignes (de l'état officiel) interrompues ou perturbées, avec la même priorité que ce qu'elles affichent. */
export function perturbed(statuses: LineStatus[], feed: TrafficFeed | null): LineStatus[] {
  return statuses.filter((s) => levelOf(s.line, s, feed) !== 'normal');
}

// --- Le détail d'une ligne ------------------------------------------------------------------------

export const currentOf = (d: LineTraffic) => d.disruptions.filter((x) => x.active && x.level !== 'info');
export const upcomingOf = (d: LineTraffic) => d.disruptions.filter((x) => !x.active && x.level !== 'info');
export const informationOf = (d: LineTraffic) => d.disruptions.filter((x) => x.level === 'info');

/** Le titre court, ou le titre complet s'il manque. */
export const titleOf = (d: TrafficDisruption) => capitalize(d.title || d.fullTitle || '');

/** Le niveau pour les couleurs : une information reste « normal », un arrêt fermé n'interrompt pas la ligne. */
export function disruptionLevel(d: TrafficDisruption): TrafficLevel {
  if (d.level === 'blocked') return d.wholeLine ? 'blocked' : 'disrupted';
  return d.level === 'disrupted' ? 'disrupted' : 'normal';
}

/** Le message sans répéter le titre quand PRIM le met en première ligne. */
export function disruptionText(d: TrafficDisruption): string {
  const lines = d.message.split('\n').filter((l) => l.length > 0);
  const title = titleOf(d);
  if (!lines.length || !title || !fold(lines[0]).includes(fold(title))) return d.message;
  return lines.slice(1).join('\n');
}

const shortDay = new Intl.DateTimeFormat('fr-FR', { timeZone: 'Europe/Paris', weekday: 'short', day: 'numeric', month: 'short' });
const parisDay = new Intl.DateTimeFormat('en-GB', { timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit' });

/** Jours entre aujourd'hui et cette date, à l'heure de Paris (0 : aujourd'hui, 1 : demain). */
function dayOffset(ms: number, now: number): number {
  const utcDay = (t: number) => {
    const p = Object.fromEntries(parisDay.formatToParts(t).map((x) => [x.type, x.value]));
    return Date.UTC(+p.year, +p.month - 1, +p.day);
  };
  return Math.round((utcDay(ms) - utcDay(now)) / DAY);
}

/** « 22:00 » (aujourd'hui), « demain 5:30 », « sam. 13 déc. 5:30 ». */
export function moment(ms: number, now: number): string {
  const time = F.time(ms);
  switch (dayOffset(ms, now)) {
    case 0: return time;
    case 1: return `demain ${time}`;
    default: return `${shortDay.format(ms)} ${time}`;
  }
}

/** En cours : « jusqu'à 23:00 », « jusqu'à demain 4:30 » ; à venir : « à partir de 17:00 ». */
export function when(d: TrafficDisruption, now: number): string | null {
  const periods = d.periods.map((p) => ({ begin: Date.parse(p.begin), end: Date.parse(p.end) }));
  const ongoing = periods.find((p) => p.begin <= now && now < p.end);
  if (ongoing) return `jusqu'à ${moment(ongoing.end, now)}`;
  const next = periods.find((p) => p.begin > now);
  return next ? `à partir de ${moment(next.begin, now)}` : null;
}

/** Un créneau : « 22:00 → demain 5:30 ». */
export const range = (period: TrafficPeriod, now: number) => `${moment(Date.parse(period.begin), now)} → ${moment(Date.parse(period.end), now)}`;

/** Les arrêts touchés : « Arrêts touchés : Châtelet, Louvre - Rivoli ». */
export function stopsText(d: TrafficDisruption): string | null {
  if (!d.stops.length) return null;
  const shown = d.stops.slice(0, 12).join(', ');
  const more = d.stops.length - 12;
  const list = more > 0 ? `${shown} et ${more} autres` : shown;
  return d.stops.length === 1 ? `Arrêt touché : ${list}` : `Arrêts touchés : ${list}`;
}

/**
 * La recherche « en direct » de X (ex-Twitter) sur la ligne : les messages des comptes officiels des lignes et des
 * voyageurs, les plus récents d'abord.
 */
export function liveSearch(line: Pick<Line, 'code' | 'mode' | 'name'>): string | null {
  const code = line.code.trim();
  if (!code) return null;
  const tag = (text: string) => text.replace(/[^\p{L}\p{N}]/gu, '');
  let query: string;
  switch (line.mode) {
    case 'metro': query = `#Ligne${tag(code)} OR "ligne ${code}" OR "métro ${code}"`; break;
    case 'rer': query = `#RER${tag(code)} OR "RER ${code}"`; break;
    case 'train': query = `#Ligne${tag(code)} OR "ligne ${code}" transilien`; break;
    case 'tram': {
      const name = code.toUpperCase().startsWith('T') ? code : `T${code}`;
      query = `#${tag(name)} OR "tram ${name}"`;
      break;
    }
    case 'bus': query = `"bus ${code}" OR "ligne ${code}"`; break;
    default: query = `"${line.name}"`;
  }
  return `https://x.com/search?${new URLSearchParams({ q: query, f: 'live' })}`;
}
