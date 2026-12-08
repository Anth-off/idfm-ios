// Carte en temps réel : la position estimée de chaque rame, tram et bus d'Île-de-France.
//
// PRIM ne donne pas le GPS des véhicules. Sa « requête globale » (SIRI Estimated Timetable : tout le réseau en
// une réponse, 1 500 requêtes par jour) donne, pour chaque course, l'heure de passage aux prochains arrêts.
// Chaque véhicule est placé sur le tracé de sa ligne entre son dernier arrêt et le suivant, d'après ces heures,
// avec une trajectoire pour les minutes à venir que l'app suit en douceur.
// Les arrêts, les tracés et les couleurs viennent des données ouvertes d'Île-de-France Mobilités.

const EARTH = 6371008.8;
const LAT0 = (48.85 * Math.PI) / 180;
/** Mètres par degré, autour de Paris (assez juste pour toute l'Île-de-France). */
const KX = (Math.cos(LAT0) * Math.PI * EARTH) / 180;
const KY = (Math.PI * EARTH) / 180;

/** Vitesse commerciale typique (m/s), quand les heures de passage ne suffisent pas à l'estimer. */
export const SPEEDS = { metro: 9, rer: 14, train: 16, tram: 5.5, bus: 4.5, cable: 5 };
/**
 * Vitesse moyenne (m/s) qu'aucun véhicule ne dépasse d'un arrêt au suivant, avec une marge pour les heures arrondies à
 * la minute (relevé du 30 novembre 2026, données propres : au plus 13 m/s sur la ligne 14, 15 pour les trams, 16 pour
 * les bus, 30 pour les RER et les trains). Au-delà, ce sont deux rames mêlées dans une même course (RATP).
 */
const MAX_SPEEDS = { metro: 20, rer: 33, train: 35, tram: 16, bus: 20, cable: 12 };
const SPEED_MARGIN = 30;
/** `distance` (m) parcourue en `seconds` : possible pour ce mode, marge comprise. */
function plausible(distance, seconds, mode) {
  return distance <= (MAX_SPEEDS[mode] ?? 20) * (seconds + SPEED_MARGIN);
}
/** Pas de temps de la trajectoire envoyée (s) et horizon (s) : l'app suit le véhicule sans attendre. */
export const STEP = 10;
export const HORIZON = 180;
/** Un arrêt à plus de cette distance du tracé n'est pas sur ce tracé (m). */
const MAX_OFFSET = 250;
/** Modes ferrés : voies parallèles, et chaque arrêt de la ligne a son propre nom. */
const RAIL = new Set(['metro', 'rer', 'train', 'tram']);
/** Modes dont les tracés servent aussi à l'envers (voies parallèles ; pas les bus : sens uniques, boucles). */
const REVERSIBLE = RAIL;
/** À égalité d'arrêts enchaînés, un tracé de l'autre sens parcouru à l'envers cède la place (m de score). */
const REVERSED_PENALTY = 150;
/**
 * Bus : PRIM ne donne souvent qu'un ou deux arrêts à venir par course (relevé du 6 décembre 2026 : 1 849 courses
 * sur 6 427 n'en ont qu'un). Les arrêts de la ligne au bord du tracé (à moins de 25 m) comblent les trous : le bus s'y
 * arrête et la fiche les annonce, à l'heure déduite de celles de PRIM.
 */
const ALONG_OFFSET = 25;
/** Bus entre deux arrêts : vitesse en roulant (m/s), sans les arrêts, et vitesse qu'il ne dépasse pas en ville. */
const BUS_RUN_SPEED = 5.5;
const BUS_MAX_RUN_SPEED = 11;
/** Tracé envoyé à l'app de part et d'autre de la trajectoire (m) : un véhicule à l'arrêt y est orienté le long de la voie. */
const PATH_MARGIN = 80;
/** Une position GPS de voyageur à plus de cette distance du tracé n'est pas sur la ligne (m). */
const GPS_OFFSET = 120;
/** Durée pendant laquelle la position GPS d'un voyageur recale encore son véhicule (ms) : sous terre, plus de GPS. */
export const OBSERVED_TTL = 180_000;
/** Durée pendant laquelle l'affluence signalée par un voyageur à bord vaut pour son véhicule (ms). */
export const CROWD_TTL = 900_000;
/** Affluence signalée : 1 places assises, 2 debout, 3 bondé. */
export const CROWD_LEVELS = new Set([1, 2, 3]);

export function lineMode(row) {
  switch (row.transportmode) {
    case 'metro': return 'metro';
    case 'tram': return 'tram';
    case 'rail': return row.networkname === 'RER' ? 'rer' : 'train';
    case 'bus': return 'bus';
    default: return 'cable';
  }
}

/** "STIF:Line::C01742:", "IDFM:C01742" ou "line:IDFM:C01742" → "C01742". */
export function lineCode(ref) {
  const match = /C\d{5}/.exec(ref ?? '');
  return match ? match[0] : null;
}

/** "STIF:StopPoint:Q:22084:" → "Q:22084" ; "STIF:StopArea:SP:45739:" → "SP:45739". */
export function stopKeyFromRef(ref) {
  const match = /StopPoint:Q:(\d+)|StopArea:SP:(\d+)/.exec(ref ?? '');
  if (!match) return null;
  return match[1] ? `Q:${match[1]}` : `SP:${match[2]}`;
}

/** "IDFM:22084" → "Q:22084" ; "IDFM:monomodalStopPlace:45739" → "SP:45739". */
export function stopKeyFromId(id) {
  const match = /^IDFM:(?:(monomodalStopPlace):)?(\d+)$/.exec(id ?? '');
  return match ? `${match[1] ? 'SP' : 'Q'}:${match[2]}` : null;
}

function fold(value) {
  return String(value ?? '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
}

function text(value) {
  if (Array.isArray(value)) return value.map((v) => v?.value ?? '').find(Boolean) ?? '';
  if (value && typeof value === 'object') return value.value ?? '';
  return typeof value === 'string' ? value : '';
}

/** Simplification de Douglas-Peucker (points en mètres), sans récursion. */
function simplify(points, tolerance) {
  if (points.length <= 2) return points;
  const keep = new Uint8Array(points.length);
  keep[0] = 1;
  keep[points.length - 1] = 1;
  const stack = [[0, points.length - 1]];
  while (stack.length) {
    const [first, last] = stack.pop();
    const [ax, ay] = points[first];
    const [bx, by] = points[last];
    const dx = bx - ax;
    const dy = by - ay;
    const length2 = dx * dx + dy * dy;
    let worst = -1;
    let index = -1;
    for (let i = first + 1; i < last; i++) {
      const [px, py] = points[i];
      let distance;
      if (length2 === 0) {
        distance = Math.hypot(px - ax, py - ay);
      } else {
        const t = Math.max(0, Math.min(1, ((px - ax) * dx + (py - ay) * dy) / length2));
        distance = Math.hypot(px - (ax + t * dx), py - (ay + t * dy));
      }
      if (distance > worst) {
        worst = distance;
        index = i;
      }
    }
    if (worst > tolerance) {
      keep[index] = 1;
      stack.push([first, index], [index, last]);
    }
  }
  return points.filter((_, i) => keep[i]);
}

/** Un morceau de tracé, en mètres : longueur cumulée, projection d'un point, point à une distance donnée. */
export class Part {
  constructor(x, y) {
    this.x = x;
    this.y = y;
    const cum = new Float64Array(x.length);
    for (let i = 1; i < x.length; i++) cum[i] = cum[i - 1] + Math.hypot(x[i] - x[i - 1], y[i] - y[i - 1]);
    this.cum = cum;
    this.length = cum[cum.length - 1] ?? 0;
    this.box = [Math.min(...x), Math.min(...y), Math.max(...x), Math.max(...y)];
  }

  static fromLonLat(coords, tolerance = 4) {
    const points = simplify(coords.map(([lon, lat]) => [lon * KX, lat * KY]), tolerance);
    return new Part(Float64Array.from(points, (p) => p[0]), Float64Array.from(points, (p) => p[1]));
  }

  /** Le même tracé parcouru dans l'autre sens. */
  reversed() {
    const part = new Part(Float64Array.from(this.x).reverse(), Float64Array.from(this.y).reverse());
    part.reverse = true;
    return part;
  }

  /**
   * Chaque passage du tracé près du point : distance le long du tracé et écart (m). Un tracé qui repasse au
   * même endroit (aller-retour) y passe plusieurs fois : un passage par portion de tracé proche du point.
   */
  project(px, py) {
    const [minX, minY, maxX, maxY] = this.box;
    if (px < minX - MAX_OFFSET || px > maxX + MAX_OFFSET || py < minY - MAX_OFFSET || py > maxY + MAX_OFFSET) return [];
    const hits = [];
    let run = null;
    for (let i = 1; i < this.x.length; i++) {
      const ax = this.x[i - 1];
      const ay = this.y[i - 1];
      const dx = this.x[i] - ax;
      const dy = this.y[i] - ay;
      const length2 = dx * dx + dy * dy;
      const t = length2 === 0 ? 0 : Math.max(0, Math.min(1, ((px - ax) * dx + (py - ay) * dy) / length2));
      const distance = Math.hypot(px - (ax + t * dx), py - (ay + t * dy));
      if (distance <= MAX_OFFSET) {
        const along = this.cum[i - 1] + t * Math.sqrt(length2);
        if (!run || distance < run.d) run = { s: along, d: distance };
      } else if (run) {
        hits.push(run);
        run = null;
      }
    }
    if (run) hits.push(run);
    return hits;
  }

  /** [x, y] (mètres) du point à `s` mètres du début du tracé. */
  xy(s) {
    const cum = this.cum;
    const clamped = Math.max(0, Math.min(this.length, s));
    let low = 0;
    let high = cum.length - 1;
    while (high - low > 1) {
      const mid = (low + high) >> 1;
      if (cum[mid] <= clamped) low = mid;
      else high = mid;
    }
    const span = cum[high] - cum[low];
    const t = span > 0 ? (clamped - cum[low]) / span : 0;
    return [this.x[low] + t * (this.x[high] - this.x[low]), this.y[low] + t * (this.y[high] - this.y[low])];
  }

  /** [lon, lat] du point à `s` mètres du début du tracé. */
  at(s) {
    const [x, y] = this.xy(s);
    return [x / KX, y / KY];
  }

  /**
   * Le cap du tracé à `s` (degrés depuis le nord, sens horaire), dans le sens où il avance : celui d'un véhicule
   * arrêté à cet endroit (à quai, au terminus), le long de la voie. Aux bouts du tracé, d'après ses derniers mètres.
   */
  bearing(s, span = 15) {
    if (!(this.length > 1)) return null;
    let from = Math.max(0, s - span);
    let to = Math.min(this.length, s + span);
    if (to - from < span) {
      if (from <= 0) to = Math.min(this.length, 2 * span);
      else from = Math.max(0, this.length - 2 * span);
    }
    const [ax, ay] = this.xy(from);
    const [bx, by] = this.xy(to);
    if (Math.hypot(bx - ax, by - ay) < 0.5) return null;
    return Math.round(((Math.atan2(bx - ax, by - ay) * 180) / Math.PI + 360) % 360) % 360;
  }
}

/**
 * Le réseau, d'après les données ouvertes : lignes (mode, couleurs), arrêts de chaque ligne et leur position
 * le long des tracés.
 */
export class Network {
  /**
   * @param {object} data
   * @param {object[]} data.lines  référentiel des lignes (id_line, shortname_line, transportmode, …)
   * @param {object[]} data.stops  arrêts par ligne (id, stop_id, stop_name, stop_lon, stop_lat)
   * @param {object[]} data.shapes tracés (GeoJSON : properties.route_id, geometry LineString ou MultiLineString)
   */
  constructor({ lines = [], stops = [], shapes = [] }) {
    this.lines = new Map();
    for (const row of lines) {
      if (!row?.id_line || (row.status && row.status !== 'active')) continue;
      this.lines.set(row.id_line, {
        code: row.shortname_line ?? row.id_line,
        name: row.name_line ?? row.shortname_line ?? '',
        mode: lineMode(row),
        color: (row.colourweb_hexa ?? '8A93A3').toUpperCase(),
        text: (row.textcolourweb_hexa ?? 'FFFFFF').toUpperCase(),
      });
    }
    this.parts = new Map();
    for (const feature of shapes) {
      const code = lineCode(feature?.properties?.route_id);
      const geometry = feature?.geometry;
      if (!code || !geometry) continue;
      const lists = geometry.type === 'LineString' ? [geometry.coordinates] : geometry.type === 'MultiLineString' ? geometry.coordinates : [];
      const parts = lists.filter((c) => Array.isArray(c) && c.length >= 2).map((c) => Part.fromLonLat(c));
      if (parts.length) this.parts.set(code, [...(this.parts.get(code) ?? []), ...parts]);
    }
    // Les tracés d'un sens sont parfois faux quand ceux de l'autre sont justes : RER A vers l'ouest, 31 km d'Auber à
    // Charles de Gaulle - Étoile par les tunnels des RER B, D et E (2,6 km vers l'est). Les voies du rail sont
    // parallèles : chaque tracé y est aussi proposé à l'envers, à la suite des autres. Le placement ne le prend que
    // s'il enchaîne mieux les arrêts de la course (choosePart).
    for (const [code, parts] of this.parts) {
      if (!REVERSIBLE.has(this.lines.get(code)?.mode)) continue;
      const count = parts.length;
      for (let i = 0; i < count; i++) parts.push(parts[i].reversed());
    }
    this.stops = new Map();
    for (const row of stops) {
      const code = lineCode(row?.id);
      const key = stopKeyFromId(row?.stop_id);
      const lon = Number(row?.stop_lon);
      const lat = Number(row?.stop_lat);
      if (!code || !key || !Number.isFinite(lon) || !Number.isFinite(lat)) continue;
      if (!this.stops.has(code)) this.stops.set(code, new Map());
      this.stops.get(code).set(key, { name: row.stop_name ?? '', x: lon * KX, y: lat * KY, on: null });
    }
    /** Les arrêts au bord de chaque morceau de tracé (calculés une fois). */
    this.along = new Map();
  }

  /**
   * Les arrêts de la ligne au bord du morceau de tracé `index` (à moins de 25 m), dans l'ordre du tracé. Un arrêt et
   * son vis-à-vis de l'autre sens (même nom, de part et d'autre de la rue) ne comptent qu'une fois : le plus proche.
   */
  stopsAlong(code, index) {
    const cacheKey = `${code}|${index}`;
    const cached = this.along.get(cacheKey);
    if (cached) return cached;
    const hits = [];
    for (const key of this.stops.get(code)?.keys() ?? []) {
      const stop = this.stop(code, key);
      for (const hit of stop.on) {
        if (hit.part === index && hit.d <= ALONG_OFFSET) hits.push({ key, name: stop.name, folded: fold(stop.name), s: hit.s, d: hit.d, x: stop.x, y: stop.y });
      }
    }
    hits.sort((a, b) => a.s - b.s);
    const list = [];
    for (const hit of hits) {
      const previous = list[list.length - 1];
      if (previous && previous.folded === hit.folded && hit.s - previous.s < 80) {
        if (hit.d < previous.d) list[list.length - 1] = hit;
        continue;
      }
      list.push(hit);
    }
    this.along.set(cacheKey, list);
    return list;
  }

  /** Les arrêts de la ligne qui portent ce nom (le terminus d'une course, quand son identifiant manque). */
  stopsNamed(code, name) {
    const wanted = fold(name);
    if (!wanted) return [];
    const keys = [];
    for (const [key, stop] of this.stops.get(code) ?? []) {
      if (fold(stop.name) === wanted) keys.push(key);
    }
    return keys;
  }

  /** L'arrêt `key` de la ligne, avec sa position le long de chaque tracé où il se trouve (calculée une fois). */
  stop(code, key) {
    const stop = this.stops.get(code)?.get(key);
    if (!stop) return null;
    if (!stop.on) {
      stop.on = [];
      (this.parts.get(code) ?? []).forEach((part, index) => {
        for (const hit of part.project(stop.x, stop.y)) stop.on.push({ part: index, s: hit.s, d: hit.d, ...(part.reverse ? { rev: true } : {}) });
      });
    }
    return stop;
  }
}

/**
 * Le passage de `stop` sur le tracé `part`, juste après (sign = 1) ou juste avant (sign = -1) la position `s`,
 * sans détour (au plus `detour` fois la distance à vol d'oiseau, plus 400 m) ; null s'il n'y en a pas.
 */
function follow(stop, part, s, sign, straight, detour = 1.8) {
  let best = null;
  for (const hit of stop.on) {
    if (hit.part !== part) continue;
    const arc = (hit.s - s) * sign;
    if (arc <= 0 || arc > straight * detour + 400) continue;
    if (!best || arc < best.arc) best = { s: hit.s, d: hit.d, arc, extra: arc - straight };
  }
  return best;
}

/** Une section guidée : au plus ce nombre d'arrêts ; une demande : au plus ce nombre de sections. */
export const SECTION_MAX_STOPS = 80;
export const SECTIONS_MAX = 12;
/** Entre deux paires d'arrêts, rester sur le même morceau de tracé vaut ce nombre de mètres d'écart (score). */
const SECTION_CONTINUITY = 40;
/** Un morceau de l'autre sens parcouru à l'envers cède la place au tracé de ce sens (m de score). */
const SECTION_REVERSED_PENALTY = 50;

/**
 * Le tracé réel d'une section d'un trajet guidé : la voie de la ligne d'un arrêt desservi au suivant. Le calculateur
 * d'itinéraires (PRIM) ne donne souvent, pour un RER ou un train, qu'une ligne droite d'une gare à l'autre : 15 km de
 * Bibliothèque François Mitterrand à Juvisy, quand la voie longe la Seine jusqu'à 3,3 km de là (RER C, 7 décembre).
 * Pour chaque paire d'arrêts qui se suivent : le morceau de tracé de la ligne qui les relie dans le bon sens, sans
 * détour (au plus 1,8 fois la distance à vol d'oiseau, plus 400 m), le même que pour la paire précédente de
 * préférence. Une paire sans morceau garde sa ligne droite.
 *
 * @param {Network} network
 * @param {string} code  la ligne (« C01727 »)
 * @param {number[][]} stops  les arrêts desservis, dans l'ordre : [lat, lon]
 * @returns {{ points: number[], pairs: number, matched: number } | null}  `points` : [lon, lat, lon, lat, …] ; null
 *   quand aucune paire n'est sur les voies de la ligne.
 */
export function sectionTrack(network, code, stops) {
  const parts = network.parts.get(code);
  if (!parts?.length || !Array.isArray(stops) || stops.length < 2) return null;
  const places = stops.map(([lat, lon]) => [lon * KX, lat * KY]);
  const hits = places.map(([x, y]) => parts.flatMap((part, index) => part.project(x, y).map((hit) => ({ part: index, s: hit.s, d: hit.d }))));
  const xs = [];
  const ys = [];
  const add = (x, y) => {
    const last = xs.length - 1;
    if (last >= 0 && Math.hypot(x - xs[last], y - ys[last]) < 1) return;
    xs.push(x);
    ys.push(y);
  };
  let previous = null;
  let matched = 0;
  for (let k = 0; k + 1 < places.length; k++) {
    const [ax, ay] = places[k];
    const [bx, by] = places[k + 1];
    const straight = Math.hypot(bx - ax, by - ay);
    let best = null;
    for (const a of hits[k]) {
      for (const b of hits[k + 1]) {
        if (b.part !== a.part) continue;
        const arc = b.s - a.s;
        if (arc <= 0 || arc > straight * 1.8 + 400) continue;
        let score = a.d + b.d + 0.05 * (arc - straight) + (parts[a.part].reverse ? SECTION_REVERSED_PENALTY : 0);
        if (previous && previous.part === a.part && Math.abs(previous.s - a.s) < 30) score -= SECTION_CONTINUITY;
        if (!best || score < best.score) best = { part: a.part, from: a.s, to: b.s, score };
      }
    }
    if (!best) {
      add(ax, ay);
      add(bx, by);
      previous = null;
      continue;
    }
    matched += 1;
    const part = parts[best.part];
    add(...part.xy(best.from));
    // Les sommets du tracé entre les deux arrêts (le premier après `from` : par dichotomie).
    let low = 0;
    let high = part.cum.length;
    while (low < high) {
      const mid = (low + high) >> 1;
      if (part.cum[mid] <= best.from) low = mid + 1;
      else high = mid;
    }
    for (let i = low; i < part.cum.length && part.cum[i] < best.to; i++) add(part.x[i], part.y[i]);
    add(...part.xy(best.to));
    previous = { part: best.part, s: best.to };
  }
  if (!matched) return null;
  const points = new Array(xs.length * 2);
  for (let i = 0; i < xs.length; i++) {
    points[2 * i] = Math.round((xs[i] / KX) * 1e5) / 1e5;
    points[2 * i + 1] = Math.round((ys[i] / KY) * 1e5) / 1e5;
  }
  return { points, pairs: places.length - 1, matched };
}

/** Heure (ms) d'un passage : estimée, sinon prévue ; départ, sinon arrivée. */
function callTime(call) {
  for (const field of ['ExpectedDepartureTime', 'ExpectedArrivalTime', 'AimedDepartureTime', 'AimedArrivalTime']) {
    const value = Date.parse(call?.[field] ?? '');
    if (Number.isFinite(value)) return value;
  }
  return null;
}

/**
 * L'arrêt en station quand PRIM ne donne qu'une heure (métro, trams et bus de la RATP : arrivée et départ confondus,
 * ou départ seul) : la rame est à quai pendant ce temps. Les RER, les trains et les autres trams ont leurs heures
 * d'arrivée et de départ (relevé du 6 décembre 2026 : 40 à 70 s d'arrêt en gare pour les RER, 20 s pour les trams).
 * Un bus s'arrête à presque chaque arrêt en ville : 15 s.
 */
export const DWELL = { metro: 20_000, tram: 20_000, bus: 15_000 };
/** Au-delà, l'écart entre l'arrivée et le départ n'est pas un arrêt en station (erreur de données) : ignoré. */
const MAX_DWELL = 30 * 60_000;
/** Au terminus d'où il part, un véhicule attend à quai au plus 10 minutes avant son départ (il n'est pas montré avant). */
const ORIGIN_WAIT = 600_000;

/**
 * L'arrivée et le départ (ms) d'un passage dont `t` est l'heure (départ, sinon arrivée) : les heures estimées quand
 * PRIM donne les deux, sinon le temps d'arrêt de l'horaire théorique ; à la même heure (métro), l'arrêt habituel du
 * mode à partir de cette heure ; au départ seul (bus), l'arrêt habituel juste avant. À l'arrivée d'une course, une
 * seule heure : pas d'arrêt.
 */
function stopTimes(call, t, mode) {
  const read = (field) => {
    const value = Date.parse(call?.[field] ?? '');
    return Number.isFinite(value) ? value : null;
  };
  const arrival = read('ExpectedArrivalTime');
  const departure = read('ExpectedDepartureTime');
  const dwell = (from, to) => (from !== null && to !== null && to - from >= 1000 && to - from <= MAX_DWELL ? to - from : null);
  const aimed = dwell(read('AimedArrivalTime'), read('AimedDepartureTime'));
  if (departure !== null && departure === t) {
    if (arrival === null) return aimed ? { arr: t - aimed, dep: t } : { arr: t - (DWELL[mode] ?? 0), dep: t };
    if (dwell(arrival, departure)) return { arr: arrival, dep: departure };
    if (Math.abs(departure - arrival) < 1000) return { arr: t, dep: t + (DWELL[mode] ?? 0) };
    return { arr: t, dep: t };
  }
  if (departure === null && arrival === null && aimed && read('AimedDepartureTime') === t) return { arr: t - aimed, dep: t };
  return { arr: t, dep: t };
}

function aimedTime(call) {
  const value = Date.parse(call?.AimedDepartureTime ?? call?.AimedArrivalTime ?? '');
  return Number.isFinite(value) ? value : null;
}

/** La distance le long du tracé à l'instant t (ms), d'après les points de passage (s et t croissants). */
function sAt(points, t) {
  if (t <= points[0].t) return points[0].s;
  for (let i = 1; i < points.length; i++) {
    if (t <= points[i].t) {
      const a = points[i - 1];
      const b = points[i];
      return b.t > a.t ? a.s + ((b.s - a.s) * (t - a.t)) / (b.t - a.t) : b.s;
    }
  }
  return points[points.length - 1].s;
}

/**
 * L'instant (ms) où les points de passage mettent le véhicule à la distance `s` (la première fois : à l'arrivée en
 * station). Avant le premier point, à la vitesse du premier tronçon (celle que les horaires lui donnent) ; après le
 * dernier, à la vitesse `speed` (m/s).
 */
function tAt(points, s, speed) {
  const first = points[0];
  if (s <= first.s) {
    let pace = speed;
    for (let i = 1; i < points.length; i++) {
      const a = points[i - 1];
      const b = points[i];
      if (b.s > a.s && b.t > a.t) {
        pace = Math.max(1, Math.min(40, (b.s - a.s) / ((b.t - a.t) / 1000)));
        break;
      }
    }
    return first.t - ((first.s - s) / pace) * 1000;
  }
  for (let i = 1; i < points.length; i++) {
    const a = points[i - 1];
    const b = points[i];
    if (s <= b.s && b.s > a.s) return a.t + ((s - a.s) / (b.s - a.s)) * (b.t - a.t);
  }
  const last = points[points.length - 1];
  return last.t + ((s - last.s) / speed) * 1000;
}

/**
 * Bus : les arrêts au bord du tracé entre deux points de passage (`along`, hors des arrêts annoncés par PRIM : `known`,
 * leurs noms) deviennent des arrêts de la trajectoire : le bus y reste 15 s (moins si l'heure du point suivant ne le
 * permet pas sans dépasser 40 km/h en roulant), et roule plus vite entre eux pour arriver à l'heure. Après le dernier
 * arrêt annoncé (`free` : vers le terminus, à vitesse typique), les arrêts s'ajoutent au temps du trajet, et le
 * terminus termine la liste. Renvoie les points complétés et ces arrêts (clé, nom, arrivée et départ en ms).
 */
export function withStopsAlong(points, along, known) {
  if (!along.length || points.length < 2) return { points, inferred: [] };
  const timeline = points.map((point) => ({ ...point }));
  const stopsAt = timeline.filter((point) => point.x !== undefined).map((point) => point.s);
  const out = [timeline[0]];
  const inferred = [];
  for (let i = 1; i < timeline.length; i++) {
    const a = out[out.length - 1];
    const b = timeline[i];
    const distance = b.s - a.s;
    const span = b.t - a.t;
    const candidates = distance > 60 && span > 0
      ? along.filter((stop) => stop.s > a.s + 20 && stop.s < b.s - 20 && !known.has(stop.folded)
        && stopsAt.every((s) => Math.abs(s - stop.s) > 40))
      : [];
    if (candidates.length) {
      const n = candidates.length;
      let run;
      let wait;
      if (b.free) {
        run = (distance / BUS_RUN_SPEED) * 1000;
        wait = DWELL.bus;
      } else {
        const fastest = (distance / BUS_MAX_RUN_SPEED) * 1000;
        wait = Math.min(DWELL.bus, Math.max(0, (span - fastest) / n));
        if (wait < 3000) wait = 0;
        run = span - n * wait;
      }
      candidates.forEach((stop, k) => {
        const arr = Math.round(a.t + ((stop.s - a.s) / distance) * run + k * wait);
        out.push({ s: stop.s, t: arr, x: stop.x, y: stop.y });
        if (wait > 0) out.push({ s: stop.s, t: arr + wait, x: stop.x, y: stop.y });
        inferred.push({ key: stop.key, name: stop.name, arr, dep: arr + wait });
      });
      if (b.free) {
        // Vers le terminus : les arrêts allongent le trajet, et ce qui suit est décalé d'autant.
        const shift = a.t + run + n * wait - b.t;
        for (let j = i; j < timeline.length; j++) timeline[j].t += shift;
      }
    }
    out.push(timeline[i]);
  }
  // Au bout du trajet vers le terminus (`free`) : l'arrêt où il s'arrête, s'il est au bord du tracé, est le dernier de
  // la fiche (il y reste : pas de départ).
  const last = out[out.length - 1];
  if (last.free) {
    const terminus = along.find((stop) => Math.abs(stop.s - last.s) <= 40 && !known.has(stop.folded)
      && stopsAt.every((s) => Math.abs(s - stop.s) > 40));
    if (terminus) inferred.push({ key: terminus.key, name: terminus.name, arr: Math.round(last.t), dep: Math.round(last.t) });
  }
  return { points: out, inferred };
}

/**
 * La trajectoire : une position toutes les 10 s pendant 3 minutes, à partir de maintenant, et le cap de la voie à
 * chacune (`h`, dans le sens de la course) : l'app oriente ainsi un véhicule qui ne bouge pas (à quai, au terminus).
 */
function sampleTrack(part, points, now) {
  const t0 = Math.floor(now / 1000 / STEP) * STEP;
  const p = [];
  const h = [];
  for (let k = 0; k * STEP <= HORIZON; k++) {
    const s = sAt(points, (t0 + k * STEP) * 1000);
    const [lon, lat] = part.at(s);
    p.push(Math.round(lon * 1e5) / 1e5, Math.round(lat * 1e5) / 1e5);
    h.push(part.bearing(s));
  }
  return { t0, p, h };
}

/**
 * La trajectoire pour l'app, au plus juste : le tracé sous le véhicule (`g`, la route ou la voie, codé comme `p`, de
 * part et d'autre de la trajectoire) et ses positions clés le long de ce tracé, de maintenant à 3 minutes (`k` :
 * secondes depuis `kt`, puis la part de la longueur de `g` déjà parcourue) : chaque arrivée et chaque départ d'un
 * arrêt. Entre deux, l'app fait avancer le véhicule sur le tracé, en douceur ; il suit ainsi exactement la route ou
 * les rails, et s'arrête vraiment à chaque arrêt.
 */
export function trajectory(part, points, now) {
  const start = now;
  const end = now + HORIZON * 1000;
  const keys = [{ t: start, s: sAt(points, start) }];
  for (const point of points) {
    if (point.t > start && point.t < end) keys.push({ t: point.t, s: point.s });
  }
  keys.push({ t: end, s: sAt(points, end) });
  let low = Infinity;
  let high = -Infinity;
  for (const key of keys) {
    low = Math.min(low, key.s);
    high = Math.max(high, key.s);
  }
  const from = Math.max(0, low - PATH_MARGIN);
  const to = Math.min(part.length, high + PATH_MARGIN);
  const length = to - from;
  const coords = [...part.at(from)];
  for (let i = 0; i < part.cum.length; i++) {
    if (part.cum[i] > from && part.cum[i] < to) coords.push(part.x[i] / KX, part.y[i] / KY);
  }
  coords.push(...part.at(to));
  const kt = Math.floor(start / 1000);
  const k = [];
  let previous = null;
  for (const key of keys) {
    const t = Math.round((key.t / 1000 - kt) * 10) / 10;
    const f = length > 0 ? Math.round(Math.min(1, Math.max(0, (key.s - from) / length)) * 1e5) / 1e5 : 0;
    if (previous && previous.t === t && previous.f === f) continue;
    k.push(t, f);
    previous = { t, f };
  }
  return { g: encodeTrack(coords), k, kt };
}

/**
 * Un véhicule qu'une nouvelle réponse met derrière l'endroit où il était montré y attend au plus 2 min 30 ; s'il le
 * faut plus longtemps, ou à plus de 1,5 km, c'est une vraie correction (une autre rame, une position fausse) : la
 * nouvelle position l'emporte.
 */
const MAX_HOLD = 150_000;
const MAX_HOLD_DISTANCE = 1500;

/**
 * Pas de retour en arrière : la nouvelle trajectoire (`points`) met le véhicule, à `now`, derrière l'endroit où la
 * précédente (`shown`) le montre, le plus souvent parce que son retard a grandi d'une réponse à l'autre (le bus 4451
 * « à quai » à 14 h 28, puis « à l'approche » à 14 h 29, le 7 décembre 2026). Il reste alors là où il était, comme
 * arrêté à un feu ou à quai, jusqu'à ce que la nouvelle trajectoire l'y rejoigne, puis il la suit. Les points d'avant
 * `now` restent ceux de la nouvelle trajectoire (un GPS de voyageur reçu entre-temps y est comparé). `speed` (m/s) :
 * au-delà du dernier point.
 */
export function holdBack(points, shown, now, speed) {
  if (!shown?.length || points.length < 2) return points;
  const was = sAt(shown, now);
  const is = sAt(points, now);
  if (!(was > is + 1) || was - is > MAX_HOLD_DISTANCE || was > points[points.length - 1].s) return points;
  const reach = tAt(points, was, speed);
  if (!(reach > now) || reach - now > MAX_HOLD) return points;
  const held = points.filter((point) => point.t < now);
  held.push({ s: was, t: now }, { s: was, t: reach });
  for (const point of points) {
    if (point.t > reach && point.s >= was) held.push(point);
  }
  return held;
}

const slotFormat = new Intl.DateTimeFormat('fr-FR', { timeZone: 'Europe/Paris', weekday: 'short', hour: '2-digit', hourCycle: 'h23' });
const slots = new Map();

/**
 * Le créneau d'une heure (heure de Paris) : type de jour (0 semaine, 1 samedi, 2 dimanche) et heure (0-23).
 * Gardé par heure : des milliers de passages par réponse globale.
 */
export function parisSlot(ms) {
  const hourKey = Math.floor(ms / 3_600_000);
  let slot = slots.get(hourKey);
  if (!slot) {
    const parts = Object.fromEntries(slotFormat.formatToParts(new Date(hourKey * 3_600_000)).map((p) => [p.type, p.value]));
    const day = parts.weekday.replace('.', '').slice(0, 3).toLowerCase();
    slot = { daytype: day === 'sam' ? 1 : day === 'dim' ? 2 : 0, hour: Number(parts.hour) };
    slots.set(hourKey, slot);
    if (slots.size > 2000) slots.delete(slots.keys().next().value);
  }
  return slot;
}

/** Le numéro du train (RER, Transilien), le même que celui des itinéraires (trip_short_name de Navitia). */
function tripName(journey) {
  const name = text(journey.VehicleJourneyName);
  if (name) return name;
  const numbers = (journey.TrainNumbers?.TrainNumberRef ?? []).map((ref) => text(ref)).filter(Boolean);
  return numbers.length ? numbers.join('-') : null;
}

/** Le véhicule avec l'affluence signalée à bord (niveau, heure en s). */
function withCrowd(vehicle, crowd) {
  return { ...vehicle, crowd: { level: crowd.level, at: Math.round(crowd.at / 1000) } };
}

function sameDestination(a, b) {
  const x = fold(a);
  const y = fold(b);
  return Boolean(x && y && (x === y || x.includes(y) || y.includes(x)));
}

/**
 * Suit les courses d'une réponse globale à l'autre, et place chaque véhicule sur sa ligne.
 * Garde, pour chaque course, le dernier arrêt passé : il sert de point de départ entre deux arrêts.
 */
export class VehicleTracker {
  constructor(network) {
    this.network = network;
    this.memory = new Map();
    /** Pour chaque véhicule placé : son morceau de tracé et ses points de passage (pour le recaler sur un GPS). */
    this.placements = new Map();
    /** Les véhicules placés de chaque ligne. */
    this.byLine = new Map();
    /** Dernière position GPS observée de chaque véhicule recalé. */
    this.observations = new Map();
    /** Le véhicule associé à chaque trajet de voyageur (identifiant tiré au hasard par l'app). */
    this.rides = new Map();
    /** Affluence signalée par les voyageurs à bord : niveau et heure, par véhicule. */
    this.crowding = new Map();
    /** Retards mesurés aux arrêts passés depuis le dernier relevé, par ligne, arrêt et créneau d'une heure. */
    this.punctuality = new Map();
  }

  /** Un passage mesuré : l'heure prévue (aimed) et la dernière heure estimée avant que l'arrêt ne disparaisse. */
  recordPassage(code, key, aimed, expected) {
    const delay = Math.max(-300, Math.min(3600, (expected - aimed) / 1000));
    const { daytype, hour } = parisSlot(aimed);
    const id = `${code}|${key}|${daytype}|${hour}`;
    const entry = this.punctuality.get(id) ?? { line: code, stop: key, daytype, hour, n: 0, sum: 0, late: 0 };
    entry.n += 1;
    entry.sum += Math.max(0, delay);
    if (delay >= 300) entry.late += 1;
    this.punctuality.set(id, entry);
  }

  /** Les passages mesurés depuis le dernier relevé (et la mémoire vidée). */
  drainPunctuality() {
    const rows = [...this.punctuality.values()];
    this.punctuality = new Map();
    return rows;
  }

  setNetwork(network) {
    this.network = network;
    this.memory.clear();
    this.placements.clear();
    this.byLine.clear();
    this.observations.clear();
    this.rides.clear();
    this.crowding.clear();
  }

  /**
   * @param {object} siri réponse de la requête globale (SIRI Estimated Timetable, JSON)
   * @param {number} now  ms
   * @returns {{ at: number, vehicles: object[], stats: object }}
   */
  update(siri, now = Date.now()) {
    const delivery = siri?.Siri?.ServiceDelivery ?? {};
    const journeys = [];
    for (const holder of delivery.EstimatedTimetableDelivery ?? []) {
      for (const frame of holder?.EstimatedJourneyVersionFrame ?? []) {
        for (const journey of frame?.EstimatedVehicleJourney ?? []) journeys.push(journey);
      }
    }
    const vehicles = [];
    const seen = new Set();
    const stats = { journeys: journeys.length, placed: 0, unknownLine: 0, noShape: 0, notRunning: 0, observed: 0 };
    // Les véhicules tels qu'ils étaient montrés : leur nouvelle trajectoire n'en part pas en arrière (voir holdBack).
    const before = this.placements;
    this.placements = new Map();
    this.byLine = new Map();
    for (const journey of journeys) {
      const id = text(journey.DatedVehicleJourneyRef) || text(journey.FramedVehicleJourneyRef?.DatedVehicleJourneyRef);
      const code = lineCode(text(journey.LineRef));
      if (!id || !code) continue;
      const line = this.network.lines.get(code);
      if (!line) {
        stats.unknownLine += 1;
        continue;
      }
      if (!this.network.parts.has(code)) {
        stats.noShape += 1;
        continue;
      }
      seen.add(id);
      const calls = [];
      for (const call of journey.EstimatedCalls?.EstimatedCall ?? []) {
        const key = stopKeyFromRef(text(call.StopPointRef));
        const t = callTime(call);
        if (!key || t === null) continue;
        calls.push({ key, t, ...stopTimes(call, t, line.mode), aimed: aimedTime(call), arrives: Boolean(call.ExpectedArrivalTime || call.AimedArrivalTime) });
      }
      // Les arrêts d'une course RATP ne viennent pas dans l'ordre des heures : on les remet dans l'ordre.
      calls.sort((a, b) => a.t - b.t);
      // Le terminus d'où part la course : son premier arrêt, sans heure d'arrivée quand les autres en ont une. Un départ
      // seul au milieu d'une course n'en est pas un (relevé du 6 décembre 2026 : 12 233 arrêts intermédiaires sans
      // arrivée), ni le premier arrêt d'une course dont aucun n'a d'arrivée, ou dont des arrêts sont déjà passés.
      const departsHere = calls.length > 0 && !calls[0].arrives && calls.some((c) => c.arrives)
        && !journey.RecordedCalls?.RecordedCall?.length;
      calls.forEach((c, i) => {
        c.origin = departsHere && i === 0;
        delete c.arrives;
      });
      const memory = this.memory.get(id) ?? { last: null, calls: [] };
      // Les arrêts de la réponse précédente qui ont disparu sont passés : le plus récent sert de départ.
      const current = new Set(calls.map((c) => c.key));
      for (const old of memory.calls) {
        if (current.has(old.key) || old.t > now + 30_000) continue;
        if (!memory.last || old.t >= memory.last.t) memory.last = { key: old.key, t: Math.min(old.t, now), dep: Math.min(old.dep ?? old.t, now) };
        // Passé : son retard compte pour la ponctualité de la ligne à cet arrêt (quand l'heure prévue est connue).
        if (old.aimed) this.recordPassage(code, old.key, old.aimed, old.t);
      }
      memory.calls = calls;
      memory.at = now;
      this.memory.set(id, memory);
      // Recalé par le GPS d'un voyageur (il y a moins de 3 min) : sa vraie position l'emporte, il peut reculer.
      const observation = this.observations.get(id);
      const previous = observation && now - observation.at <= OBSERVED_TTL ? null : before.get(id);
      const placed = this.place(id, code, line, journey, calls, memory.last, now, previous);
      if (placed) {
        vehicles.push(placed.vehicle);
        this.placements.set(id, { code, mode: line.mode, part: placed.part, points: placed.points, base: placed.vehicle });
        if (!this.byLine.has(code)) this.byLine.set(code, []);
        this.byLine.get(code).push(id);
        stats.placed += 1;
      } else {
        stats.notRunning += 1;
      }
    }
    // Les positions GPS récentes des voyageurs recalent encore leur véhicule : les horaires de PRIM n'en tiennent pas
    // compte (un bus coincé dans un bouchon y reste « à l'heure » plusieurs minutes).
    const index = new Map(vehicles.map((vehicle, i) => [vehicle.id, i]));
    for (const [id, observation] of this.observations) {
      const placement = this.placements.get(id);
      const corrected = placement && now - observation.at <= OBSERVED_TTL ? this.recalibrate(placement, observation, now) : null;
      if (!corrected) {
        this.observations.delete(id);
        continue;
      }
      vehicles[index.get(id)] = corrected;
      stats.observed += 1;
    }
    for (const [ride, entry] of this.rides) {
      if (now - entry.seen > 600_000) this.rides.delete(ride);
    }
    // L'affluence signalée à bord, un quart d'heure.
    for (const [id, crowd] of this.crowding) {
      const i = index.get(id);
      if (now - crowd.at > CROWD_TTL || i === undefined) {
        if (now - crowd.at > CROWD_TTL) this.crowding.delete(id);
        continue;
      }
      vehicles[i] = withCrowd(vehicles[i], crowd);
    }
    for (const vehicle of vehicles) this.placements.get(vehicle.id).current = vehicle;
    // Les courses absentes depuis 10 minutes sont oubliées.
    for (const [id, memory] of this.memory) {
      if (!seen.has(id) && now - memory.at > 600_000) this.memory.delete(id);
    }
    const lines = {};
    for (const vehicle of vehicles) {
      const line = this.network.lines.get(vehicle.line);
      if (line && !lines[vehicle.line]) lines[vehicle.line] = { code: line.code, mode: line.mode, color: line.color, text: line.text };
    }
    return { at: now, vehicles, lines, stats };
  }

  /**
   * Le morceau de tracé de la course. Les tracés d'IDFM sont des parcours complets, chacun dans un sens (43 pour
   * le RER A), et certains repassent plusieurs fois au même endroit : on retient le passage au prochain arrêt
   * suivi, plus loin et sans détour, de l'arrêt suivant ou du terminus de la course (et précédé du dernier arrêt
   * passé), et parmi eux celui d'où l'on rejoint, dans l'ordre, le plus d'arrêts suivants (`later`) : un tracé qui
   * fait l'aller et le retour passe aussi par le terminus, mais les arrêts suivants y sont derrière. `room` : la
   * distance à parcourir avant le prochain arrêt, quand le dernier arrêt n'est pas connu. `far` : `ahead` est le
   * terminus, loin, que le tracé peut rejoindre par un plus long chemin (boucles, branches). `terminal` : la course
   * finit à ce terminus (train, métro, tram) ; sur un tracé qui fait l'aller et le retour, un arrêt suivant qui n'est
   * qu'après le demi-tour ne compte pas (une autre rame). `end` : où est ce terminus sur le tracé retenu.
   */
  choosePart(next, ahead, behind, room = 0, later = [], far = false, terminal = false) {
    let best = null;
    for (const hit of next.stop.on) {
      let score = hit.d + Math.max(0, room - hit.s) * 0.1;
      let consistent = 0;
      let rejected = false;
      let end = Infinity;
      for (const [ref, sign] of [[ahead, 1], [behind, -1]]) {
        if (!ref?.stop?.on?.length) continue;
        const straight = Math.hypot(ref.stop.x - next.stop.x, ref.stop.y - next.stop.y);
        const other = follow(ref.stop, hit.part, hit.s, sign, straight, sign > 0 && far ? 4 : 1.8);
        if (!other) {
          // Sur ce tracé sans passer au bon endroit dans le bon sens : ce n'est pas le parcours de la course.
          if (ref.stop.on.some((o) => o.part === hit.part)) rejected = true;
          else score += 300;
          continue;
        }
        consistent += 1;
        score += other.d + 0.05 * other.extra;
        if (sign > 0 && terminal) end = other.s;
      }
      if (rejected || ((ahead?.stop?.on?.length || behind?.stop?.on?.length) && !consistent)) continue;
      let followed = 0;
      let s = hit.s;
      let from = next.stop;
      for (const call of later) {
        const step = follow(call.stop, hit.part, s, 1, Math.hypot(call.stop.x - from.x, call.stop.y - from.y));
        if (!step || step.s > end + 30) continue;
        followed += 1;
        s = step.s;
        from = call.stop;
      }
      if (hit.rev) score += REVERSED_PENALTY;
      if (!best || followed > best.followed || (followed === best.followed && score < best.score)) {
        best = { part: hit.part, s: hit.s, score, followed, end };
      }
    }
    return best;
  }

  /** Le véhicule d'une course, placé sur sa ligne avec sa trajectoire, ou null s'il ne roule pas. */
  place(id, code, line, journey, calls, last, now, previous = null) {
    const network = this.network;
    // Les passages à venir (et au plus une minute de retard sur un départ déjà passé).
    const upcoming = calls.filter((c) => c.dep >= now - 60_000);
    if (!upcoming.length) return null;
    // Le prochain arrêt : le premier qu'il n'a pas encore quitté (il peut y être à quai).
    let index = upcoming.findIndex((c) => c.dep >= now);
    if (index < 0) index = upcoming.length - 1;
    const next = upcoming[index];
    // Pas encore en service : départ du terminus dans plus de 10 minutes, ou premier passage dans plus de 20.
    if (next.origin && next.t - now > ORIGIN_WAIT) return null;
    if (next.arr - now > 1_200_000) return null;

    const withStop = (a) => ({ ...a, stop: network.stop(code, a.key) });
    const future = upcoming.slice(index).map(withStop).filter((a) => a.stop?.on?.length);
    if (!future.length) return null;
    const first = future[0];
    // L'arrêt d'où il vient : le dernier quitté de la course (il y a moins d'une minute), sinon celui gardé en mémoire.
    // Il sert de départ à la trajectoire, et à la fiche (« parti de … »). La RATP mêle parfois les prévisions de deux
    // rames dans une course : un arrêt qu'il aurait fallu quitter à une vitesse impossible n'est pas retenu.
    const remembered = last && last.t <= now && !upcoming.some((c) => c.key === last.key) ? last : null;
    const reachable = (c) => {
      const seconds = (first.arr - (c.dep ?? c.t)) / 1000;
      return seconds > 0 && plausible(Math.hypot(c.stop.x - first.stop.x, c.stop.y - first.stop.y), seconds, line.mode);
    };
    const origins = [index > 0 ? upcoming[index - 1] : null, remembered]
      .map((c) => (c ? withStop({ ...c, past: true }) : null))
      .filter((c) => c?.stop && reachable(c));
    const from = origins[0] ?? null;
    const behind = origins.find((c) => c.stop.on?.length) ?? null;
    const fromName = from?.stop.name ?? '';
    const room = behind?.stop?.on?.length ? 0 : ((SPEEDS[line.mode] ?? 6) * Math.max(0, first.arr - now)) / 1000;
    // Le sens : vers le terminus de la course (par son identifiant, puis par son nom), le plus sûr (la RATP mêle
    // parfois les prévisions de deux rames) ; sinon vers l'arrêt suivant.
    const destinations = [stopKeyFromRef(text(journey.DestinationRef)), ...network.stopsNamed(code, text(journey.DestinationName))]
      .filter((k, i, all) => k && k !== first.key && all.indexOf(k) === i)
      .map((key) => withStop({ key }))
      .filter((a) => a.stop?.on?.length);
    let chosen = null;
    const later = future.slice(1, 7);
    for (const ahead of [...destinations, future[1], null]) {
      if (ahead === undefined) continue;
      const far = destinations.includes(ahead);
      chosen = this.choosePart(first, ahead, behind, room, later, far, far && RAIL.has(line.mode));
      if (chosen) break;
    }
    if (!chosen) return null;
    const part = network.parts.get(code)[chosen.part];
    // Au-delà du terminus de la course sur son tracé (un tracé qui fait l'aller et le retour, comme certains du métro 7),
    // ce n'est plus son parcours : un arrêt qui n'y est qu'après le demi-tour est la prévision d'une autre rame.
    const beyond = (s) => s > chosen.end + 30;

    // Points de passage (distance le long du tracé, heure) dans le sens du tracé, sans retour en arrière ni détour :
    // à chaque arrêt, l'arrivée puis le départ (le véhicule y reste à quai entre les deux).
    let points = [];
    if (behind?.stop?.on?.length) {
      const back = follow(behind.stop, chosen.part, chosen.s, -1, Math.hypot(behind.stop.x - first.stop.x, behind.stop.y - first.stop.y));
      const left = behind.dep ?? behind.t;
      if (back && left < first.arr) points.push({ s: back.s, t: left });
    }
    const stopAt = (s, anchor) => {
      points.push({ s, t: anchor.arr, x: anchor.stop.x, y: anchor.stop.y });
      if (anchor.dep > anchor.arr) points.push({ s, t: anchor.dep, x: anchor.stop.x, y: anchor.stop.y });
    };
    stopAt(chosen.s, first);
    let lastAnchor = first;
    // Les arrêts de cette rame : plus loin sur le tracé, plus tard, et atteints à une vitesse possible. Les autres sont
    // ceux d'une autre rame (la RATP en mêle plusieurs dans une course), ou hors du parcours.
    const chain = [first];
    for (const anchor of future.slice(1)) {
      const previous = points[points.length - 1];
      const hit = follow(anchor.stop, chosen.part, previous.s, 1, Math.hypot(anchor.stop.x - previous.x, anchor.stop.y - previous.y));
      if (!hit || beyond(hit.s) || anchor.arr < previous.t || !plausible(hit.s - previous.s, (anchor.arr - previous.t) / 1000, line.mode)) continue;
      stopAt(hit.s, anchor);
      lastAnchor = anchor;
      chain.push(anchor);
    }
    // Une course qui mêle plusieurs rames : deux arrêts qui se suivent (dans l'ordre des heures) trop loin l'un de l'autre
    // pour le temps qui les sépare. Sa fiche ne montre alors que les arrêts de cette rame, dans l'ordre du parcours.
    const mixed = future.some((c, i) => i > 0
      && !plausible(Math.hypot(c.stop.x - future[i - 1].stop.x, c.stop.y - future[i - 1].stop.y), (c.arr - future[i - 1].dep) / 1000, line.mode));
    // Un arrêt de la course qui n'est sur son tracé que derrière le prochain arrêt : déjà passé, c'est la prévision d'une
    // autre rame (RATP : 1 bus sur 3, quelques trams et métros ; jamais un RER ni un train de la SNCF, relevé du
    // 30 novembre). La fiche ne le montre pas : il y passait pour le prochain arrêt, derrière le véhicule. De même pour
    // un arrêt qui n'est sur le tracé qu'au-delà du terminus de la course, et, en métro et en tram, pour un arrêt absent
    // du tracé qui mène à son terminus : sur une autre branche (métro 7 et 13), c'est la prévision d'une rame qui y va.
    // Pas pour les RER et les trains : leurs prévisions sont propres, et leur tracé peut s'arrêter avant une branche.
    const branches = (line.mode === 'metro' || line.mode === 'tram') && Number.isFinite(chosen.end);
    const passed = (c) => {
      if (c.key === first.key) return false;
      const on = network.stop(code, c.key)?.on ?? [];
      const hits = on.filter((hit) => hit.part === chosen.part);
      if (!hits.length) return branches && on.length > 0;
      return hits.every((hit) => hit.s < chosen.s - 30 || beyond(hit.s));
    };
    let waiting = false;
    if (points[0].t > now) {
      // Pas de dernier arrêt connu : on remonte le tracé depuis le prochain arrêt, à la vitesse de la course
      // (d'après les deux prochains passages) ou à une vitesse typique. Au terminus, le véhicule attend à quai.
      const a = points[0];
      let speed = SPEEDS[line.mode] ?? 6;
      for (let i = 1; i < points.length; i++) {
        const [p, q] = [points[i - 1], points[i]];
        if (q.s <= p.s || q.t <= p.t) continue;
        speed = Math.max(speed * 0.4, Math.min(speed * 2.5, (q.s - p.s) / ((q.t - p.t) / 1000)));
        break;
      }
      if (next.origin) {
        // Au terminus d'où il part : il attend à quai jusqu'à son départ.
        points.unshift({ s: a.s, t: now });
        if (first.key === next.key) waiting = true;
      } else {
        const back = (speed * (a.t - now)) / 1000;
        if (back > a.s) {
          // Plus loin que le début du tracé : la rame attend au terminus, puis part pour arriver à l'heure.
          points.unshift({ s: 0, t: now }, { s: 0, t: Math.max(now, a.t - (a.s / speed) * 1000) });
        } else {
          points.unshift({ s: a.s - back, t: now });
        }
      }
    }

    // Après le dernier passage connu : 20 s d'arrêt (s'il n'en a pas déjà un), puis le véhicule repart vers son
    // terminus (ou la fin du tracé) à vitesse typique, pour ne pas rester figé jusqu'à la réponse suivante. Arrivé à
    // son terminus, il y reste : le tracé peut continuer au-delà (une course qui s'arrête avant le bout de la ligne).
    const terminus = new Set([stopKeyFromRef(text(journey.DestinationRef)), ...network.stopsNamed(code, text(journey.DestinationName))]);
    if (!terminus.has(lastAnchor.key)) {
      const lastPoint = points[points.length - 1];
      const speed = SPEEDS[line.mode] ?? 6;
      let end = part.length;
      for (const destination of destinations) {
        const hit = follow(destination.stop, chosen.part, lastPoint.s, 1, Math.hypot(destination.stop.x - (lastPoint.x ?? first.stop.x), destination.stop.y - (lastPoint.y ?? first.stop.y)));
        if (hit) {
          end = hit.s;
          break;
        }
      }
      if (end > lastPoint.s + 1) {
        const departs = lastPoint.t + (lastAnchor.dep > lastAnchor.arr ? 0 : 20_000);
        points.push({ s: lastPoint.s, t: departs }, { s: end, t: departs + ((end - lastPoint.s) / speed) * 1000, free: true });
      }
    }

    // Bus : PRIM ne donne souvent qu'un arrêt à venir. Les arrêts au bord du tracé comblent les trous : le bus s'y
    // arrête, et sa fiche les annonce (avec ceux de PRIM qui sont bien les siens, ceux de la chaîne).
    let shown = null;
    if (line.mode === 'bus') {
      const known = new Set(chain.map((c) => fold(c.stop.name)));
      if (from) known.add(fold(from.stop.name));
      const filled = withStopsAlong(points, network.stopsAlong(code, chosen.part), known);
      points = filled.points;
      const guessed = filled.inferred.filter((stop) => stop.dep >= now - 30_000)
        .map((stop) => ({ key: stop.key, t: stop.dep, arr: stop.arr, dep: stop.dep, aimed: null }));
      shown = [...chain, ...guessed].sort((a, b) => a.t - b.t);
    }
    const lead = shown?.find((c) => c.t >= now) ?? first;
    // Sur le même morceau de tracé qu'à la réponse précédente : pas de retour en arrière (voir holdBack).
    if (previous?.part === chosen.part) points = holdBack(points, previous.displayed ?? previous.points, now, SPEEDS[line.mode] ?? 6);

    // La trajectoire : une position toutes les 10 s pendant 3 minutes, et le tracé sous le véhicule avec ses positions
    // clés (l'app suit ainsi la route ou les rails, et arrête le véhicule à chaque arrêt).
    const { t0, p, h } = sampleTrack(part, points, now);
    const vehicle = {
      id,
      line: code,
      mode: line.mode,
      dest: text(journey.DestinationName) || text(journey.DirectionName),
      trip: tripName(journey),
      next: network.stops.get(code)?.get(lead.key)?.name ?? first.stop.name,
      nextAt: Math.round(lead.t / 1000),
      delay: first.aimed ? Math.round((first.t - first.aimed) / 1000) : null,
      ...(fromName && from.key !== first.key ? { prev: { name: fromName, at: Math.round((from.dep ?? from.t) / 1000) } } : {}),
      t0,
      p,
      h,
      ...trajectory(part, points, now),
      // `at` : le départ (l'heure des horaires) ; `arr` : l'arrivée à quai, quand il y reste (RER, trains). Au
      // terminus d'où il part, il est à quai depuis qu'il est montré (10 minutes avant son départ au plus).
      calls: (shown ?? (mixed ? chain : upcoming.slice(index).filter((c) => !passed(c)))).slice(0, 12).map((c) => {
        const arr = waiting && c.key === next.key && c.t === next.t ? c.t - ORIGIN_WAIT : c.arr;
        return {
          key: c.key,
          name: network.stops.get(code)?.get(c.key)?.name ?? '',
          at: Math.round(c.t / 1000),
          ...(Math.round(arr / 1000) < Math.round(c.t / 1000) ? { arr: Math.round(arr / 1000) } : {}),
          delay: c.aimed ? Math.round((c.t - c.aimed) / 1000) : null,
        };
      }),
    };
    return { vehicle, part: chosen.part, points };
  }

  /**
   * La position GPS d'un voyageur à bord, envoyée sans compte ni identifiant de l'appareil (un identifiant tiré au
   * hasard pour chaque trajet) : le véhicule qu'il emprunte est recalé sur sa vraie position, et ses heures de
   * passage suivantes décalées d'autant. Le véhicule est celui de la ligne dont le tracé passe sous le GPS, dans le
   * sens où le voyageur avance, au plus près de sa position estimée ; le numéro du train (RER, Transilien) tranche.
   * @param {{ ride: string, line: string, trip?: string|null, dest?: string|null,
   *   points: { t: number, lat: number, lon: number, acc?: number }[] }} probe  t en secondes
   * @returns {object|null} le véhicule recalé, ou null (position inexploitable, aucun véhicule vraisemblable)
   */
  observe(probe, now = Date.now()) {
    const code = lineCode(probe?.line);
    const fixes = (probe?.points ?? [])
      .filter((f) => Number.isFinite(f?.t) && Number.isFinite(f?.lat) && Number.isFinite(f?.lon) && (f.acc ?? 0) <= 60
        && f.t * 1000 <= now + 10_000 && now - f.t * 1000 <= OBSERVED_TTL)
      .sort((a, b) => a.t - b.t);
    if (!code || !fixes.length || !probe.ride) return null;
    const fix = fixes[fixes.length - 1];
    const firstFix = fixes[0];
    const known = this.rides.get(probe.ride);
    // Un nouveau trajet doit montrer au moins 10 s de positions (le sens de marche, une position plausible).
    if (!known && fix.t - firstFix.t < 10) return null;
    const moved = Math.hypot((fix.lon - firstFix.lon) * KX, (fix.lat - firstFix.lat) * KY) > 40;
    let best = null;
    for (const id of this.byLine.get(code) ?? []) {
      const placement = this.placements.get(id);
      const part = this.network.parts.get(code)?.[placement?.part];
      if (!part) continue;
      const hits = part.project(fix.lon * KX, fix.lat * KY).filter((h) => h.d <= GPS_OFFSET);
      if (!hits.length) continue;
      const sModel = sAt(placement.points, fix.t * 1000);
      const hit = hits.reduce((a, b) => (Math.abs(a.s - sModel) <= Math.abs(b.s - sModel) ? a : b));
      // Le tracé est orienté dans le sens de la course : un voyageur qui y recule est dans l'autre sens.
      if (moved) {
        const before = part.project(firstFix.lon * KX, firstFix.lat * KY).filter((h) => h.d <= GPS_OFFSET);
        const prior = before.length ? before.reduce((a, b) => (Math.abs(a.s - hit.s) <= Math.abs(b.s - hit.s) ? a : b)) : null;
        if (prior && hit.s < prior.s - 30) continue;
      }
      const vehicle = placement.base;
      // Deux numéros de train différents : ce n'est pas ce train.
      if (probe.trip && vehicle.trip && fold(probe.trip) !== fold(vehicle.trip)) continue;
      const gap = Math.abs(hit.s - sModel);
      if (gap > Math.max(2500, (SPEEDS[placement.mode] ?? 6) * 600)) continue;
      let score = gap + hit.d * 2;
      if (probe.trip && vehicle.trip) score -= 1e6;
      if (probe.dest && vehicle.dest && !sameDestination(probe.dest, vehicle.dest)) score += 1500;
      if (known?.id === id) score -= 800;
      if (!best || score < best.score) best = { id, placement, s: hit.s, score };
    }
    if (!best) return null;
    this.rides.set(probe.ride, { id: best.id, seen: now });
    const observation = { at: fix.t * 1000, lon: fix.lon, lat: fix.lat, s: best.s, part: best.placement.part };
    const recalibrated = this.recalibrate(best.placement, observation, now);
    if (!recalibrated) return null;
    this.observations.set(best.id, observation);
    const crowd = this.crowding.get(best.id);
    const corrected = crowd && now - crowd.at <= CROWD_TTL ? withCrowd(recalibrated, crowd) : recalibrated;
    best.placement.current = corrected;
    return corrected;
  }

  /**
   * L'affluence signalée par un voyageur à bord (sans compte ni position) : rattachée à son véhicule, celui de son
   * trajet s'il partage sa position, sinon celui de la ligne qui doit passer à son arrêt de descente à l'heure dite
   * (à 2 min 30 près ; le numéro du train tranche).
   * @param {{ ride?: string|null, line: string, stop: string, at: number, level: number, trip?: string|null }} report  at en s
   * @returns {object|null} le véhicule avec son affluence, ou null (véhicule introuvable)
   */
  reportCrowding(report, now = Date.now()) {
    const code = lineCode(report?.line);
    if (!code || !CROWD_LEVELS.has(report.level)) return null;
    let id = report.ride ? this.rides.get(report.ride)?.id : null;
    if (id && this.placements.get(id)?.code !== code) id = null;
    if (!id) {
      let best = null;
      for (const candidate of this.byLine.get(code) ?? []) {
        const vehicle = this.placements.get(candidate)?.base;
        if (!vehicle) continue;
        if (report.trip && vehicle.trip && fold(report.trip) !== fold(vehicle.trip)) continue;
        for (const call of vehicle.calls) {
          if (call.key !== report.stop) continue;
          const gap = Math.abs(call.at - report.at);
          if (gap <= 150 && (!best || gap < best.gap)) best = { id: candidate, gap };
        }
      }
      id = best?.id ?? null;
    }
    const placement = id ? this.placements.get(id) : null;
    if (!placement) return null;
    const crowd = { level: report.level, at: now };
    this.crowding.set(id, crowd);
    placement.current = withCrowd(placement.current ?? placement.base, crowd);
    return placement.current;
  }

  /**
   * Le véhicule recalé sur une position observée : il y est à l'heure du GPS, puis repart vers les arrêts suivants
   * avec le même décalage sur leurs heures de passage. null si la position n'est plus sur son tracé.
   */
  recalibrate(placement, observation, now) {
    const part = this.network.parts.get(placement.code)?.[placement.part];
    if (!part) return null;
    let s = observation.s;
    if (observation.part !== placement.part) {
      // Le véhicule a été replacé sur un autre morceau de tracé : on y reprojette la position.
      const sModel = sAt(placement.points, observation.at);
      const hits = part.project(observation.lon * KX, observation.lat * KY).filter((h) => h.d <= GPS_OFFSET);
      if (!hits.length) return null;
      s = hits.reduce((a, b) => (Math.abs(a.s - sModel) <= Math.abs(b.s - sModel) ? a : b)).s;
      observation.s = s;
      observation.part = placement.part;
    }
    const speed = SPEEDS[placement.mode] ?? 6;
    // Le décalage : en retard (positif) si les horaires le mettaient ici plus tôt. Au plus 10 min d'avance, 30 de retard.
    const shift = Math.max(-600_000, Math.min(1_800_000, observation.at - tAt(placement.points, s, speed)));
    const points = [{ s, t: observation.at }];
    for (const point of placement.points) {
      if (point.s <= s + 1) continue;
      points.push({ s: point.s, t: Math.max(points[points.length - 1].t, point.t + shift) });
    }
    const { t0, p, h } = sampleTrack(part, points, now);
    const path = trajectory(part, points, now);
    // Ce qui est montré : la réponse suivante n'en partira pas en arrière une fois le GPS expiré (voir holdBack).
    placement.displayed = points;
    // Les arrêts que les horaires lui faisaient atteindre après cet endroit sont décalés ; `was` garde l'heure
    // annoncée, pour retrouver ces passages dans les horaires de l'app.
    const modelAt = observation.at - shift;
    const base = placement.base;
    const calls = base.calls.map((c) => (c.at * 1000 > modelAt
      ? {
        ...c,
        at: Math.round(c.at + shift / 1000),
        ...(c.arr !== undefined ? { arr: Math.round(c.arr + shift / 1000) } : {}),
        was: c.at,
        delay: c.delay === null ? null : Math.round(c.delay + shift / 1000),
      }
      : { ...c, was: c.at }));
    const upcoming = calls.find((c) => c.at * 1000 >= now);
    return {
      ...base,
      next: upcoming?.name || base.next,
      nextAt: upcoming?.at ?? base.nextAt,
      delay: base.delay === null ? null : Math.round(base.delay + shift / 1000),
      t0,
      p,
      h,
      ...path,
      calls,
      observed: { at: Math.round(observation.at / 1000), shift: Math.round(shift / 1000) },
    };
  }
}

/** La position (lon, lat) d'un véhicule à l'instant `nowSec`, d'après sa trajectoire ; null si elle est périmée. */
export function positionAt(vehicle, nowSec) {
  const count = vehicle.p.length / 2;
  const index = (nowSec - vehicle.t0) / STEP;
  if (index > count - 1 + 12) return null; // plus de 2 minutes après la fin de la trajectoire
  const i = Math.max(0, Math.min(count - 1, index));
  const low = Math.floor(i);
  const high = Math.min(count - 1, low + 1);
  const f = i - low;
  return [
    vehicle.p[low * 2] + (vehicle.p[high * 2] - vehicle.p[low * 2]) * f,
    vehicle.p[low * 2 + 1] + (vehicle.p[high * 2 + 1] - vehicle.p[low * 2 + 1]) * f,
  ];
}

const PRIORITY = { rer: 0, train: 0, metro: 1, tram: 2, cable: 2, bus: 3 };

/**
 * Les véhicules d'une zone (bbox = [ouest, sud, est, nord]), trajectoire à partir de maintenant.
 * Trains, métros et trams d'abord ; au-delà de `limit`, la réponse le signale (`truncated`).
 */
/**
 * Les véhicules d'une zone [ouest, sud, est, nord] à l'instant `nowSec`, RER et trains d'abord, puis métros, trams
 * et bus, au plus `limit`. Chaque trajectoire part de maintenant ; `horizon` (secondes) la raccourcit : l'app qui
 * redemande toutes les 30 s n'a pas besoin des 3 minutes entières.
 * `include` : le véhicule dont la fiche est ouverte, toujours renvoyé (même hors de la zone ou d'un mode décoché) :
 * la carte qui le suit garde sa vraie position. Sans lui, une prévision qui le déplace hors de la petite zone suivie
 * le laissait figé à l'écran sur sa trajectoire d'avant, en désaccord avec sa fiche.
 */
export function queryVehicles(snapshot, { bbox, modes = null, nowSec = Math.round(Date.now() / 1000), limit = 500, horizon = null, include = null } = {}) {
  const [west, south, east, north] = bbox;
  const found = [];
  let extra = null;
  for (const vehicle of snapshot?.vehicles ?? []) {
    const wanted = include !== null && vehicle.id === include;
    if (modes && !modes.has(vehicle.mode) && !wanted) continue;
    const position = positionAt(vehicle, nowSec);
    if (!position) continue;
    const [lon, lat] = position;
    if (lon < west || lon > east || lat < south || lat > north) {
      if (wanted) extra = vehicle;
      continue;
    }
    if (wanted && modes && !modes.has(vehicle.mode)) {
      extra = vehicle;
      continue;
    }
    found.push(vehicle);
  }
  found.sort((a, b) => (PRIORITY[a.mode] ?? 4) - (PRIORITY[b.mode] ?? 4));
  // Le véhicule suivi passe avant les autres : la limite ne l'écarte jamais.
  if (include !== null) {
    const i = found.findIndex((vehicle) => vehicle.id === include);
    if (i > 0) found.unshift(...found.splice(i, 1));
  }
  const kept = found.slice(0, limit);
  if (extra) kept.unshift(extra);
  const lines = {};
  const vehicles = kept.map((vehicle) => {
    const count = vehicle.p.length / 2;
    const skip = Math.max(0, Math.min(count - 1, Math.floor((nowSec - vehicle.t0) / STEP)));
    const end = horizon ? Math.min(count, skip + Math.ceil(horizon / STEP) + 1) : count;
    const line = snapshot.lines?.[vehicle.line];
    if (line && !lines[vehicle.line]) lines[vehicle.line] = line;
    return {
      id: vehicle.id,
      line: vehicle.line,
      dest: vehicle.dest,
      next: vehicle.next,
      nextAt: vehicle.nextAt,
      delay: vehicle.delay,
      t0: vehicle.t0 + skip * STEP,
      p: encodeTrack(vehicle.p.slice(skip * 2, end * 2)),
      // Le cap de la voie là où il est (sens de la course) : l'app oriente ainsi un véhicule qui ne bouge pas.
      ...(Number.isFinite(vehicle.h?.[skip]) ? { heading: vehicle.h[skip] } : {}),
      // Le tracé sous le véhicule et ses positions clés : l'app le fait avancer exactement sur la route ou la voie.
      ...(vehicle.g && vehicle.k ? { g: vehicle.g, k: vehicle.k, kt: vehicle.kt } : {}),
      // Position réelle : recalé sur le GPS d'un voyageur à bord il y a moins de 3 minutes.
      ...(isObserved(vehicle, nowSec) ? { observed: vehicle.observed } : {}),
      ...(isCrowded(vehicle, nowSec) ? { crowd: vehicle.crowd } : {}),
    };
  });
  // `updated` : l'heure des données (la dernière réponse de PRIM) : l'app voit quand elles vieillissent.
  const updated = Number.isFinite(snapshot?.at) ? Math.round(snapshot.at / 1000) : nowSec;
  return { at: nowSec, updated, step: STEP, truncated: found.length > kept.length, lines, vehicles };
}

/**
 * Trajectoire compacte : le premier point en cent-millièmes de degré (environ 1 m), puis l'écart de chaque point
 * au précédent (quelques chiffres) : 3 à 4 fois moins d'octets.
 */
export function encodeTrack(p) {
  const out = new Array(p.length);
  let lon = 0;
  let lat = 0;
  for (let i = 0; i < p.length; i += 2) {
    const x = Math.round(p[i] * 1e5);
    const y = Math.round(p[i + 1] * 1e5);
    out[i] = x - lon;
    out[i + 1] = y - lat;
    lon = x;
    lat = y;
  }
  return out;
}

export function decodeTrack(encoded) {
  const out = new Array(encoded.length);
  let lon = 0;
  let lat = 0;
  for (let i = 0; i < encoded.length; i += 2) {
    lon += encoded[i];
    lat += encoded[i + 1];
    out[i] = lon / 1e5;
    out[i + 1] = lat / 1e5;
  }
  return out;
}

/** Le détail d'un véhicule : ses prochains arrêts. */
export function vehicleDetail(snapshot, id, nowSec = Math.round(Date.now() / 1000)) {
  const vehicle = snapshot?.vehicles?.find((v) => v.id === id);
  if (!vehicle) return null;
  const line = snapshot.lines?.[vehicle.line];
  // Où il est maintenant [longitude, latitude] : l'app y emmène la carte (Live Activity touchée).
  const position = positionAt(vehicle, nowSec);
  return {
    id: vehicle.id,
    line: { id: vehicle.line, ...(line ?? {}) },
    dest: vehicle.dest,
    delay: vehicle.delay,
    ...(vehicle.prev ? { prev: vehicle.prev } : {}),
    ...(position ? { pos: position.map((value) => Math.round(value * 1e5) / 1e5) } : {}),
    calls: vehicle.calls.map(({ name, at, arr, delay }) => ({ name, at, ...(arr !== undefined ? { arr } : {}), delay })),
    ...(isObserved(vehicle, nowSec) ? { observed: vehicle.observed } : {}),
    ...(isCrowded(vehicle, nowSec) ? { crowd: vehicle.crowd } : {}),
  };
}

function isObserved(vehicle, nowSec) {
  return Boolean(vehicle.observed && nowSec - vehicle.observed.at <= OBSERVED_TTL / 1000);
}

function isCrowded(vehicle, nowSec) {
  return Boolean(vehicle.crowd && nowSec - vehicle.crowd.at <= CROWD_TTL / 1000);
}

/**
 * Les véhicules dont des voyageurs à bord ont donné des nouvelles, pour les horaires de l'app : recalés sur un GPS
 * (moins de 3 minutes : `observed`, et pour chaque arrêt à venir l'heure corrigée `at` et l'heure annoncée `was` qui
 * permet de retrouver le passage) et/ou avec l'affluence signalée à bord (moins d'un quart d'heure : `crowd`).
 */
export function queryObserved(snapshot, { lines = null, nowSec = Math.round(Date.now() / 1000) } = {}) {
  const vehicles = [];
  for (const vehicle of snapshot?.vehicles ?? []) {
    const observed = isObserved(vehicle, nowSec);
    const crowded = isCrowded(vehicle, nowSec);
    if ((!observed && !crowded) || (lines && !lines.has(vehicle.line))) continue;
    vehicles.push({
      id: vehicle.id,
      line: vehicle.line,
      dest: vehicle.dest,
      trip: vehicle.trip ?? null,
      ...(observed ? { observed: vehicle.observed } : {}),
      ...(crowded ? { crowd: vehicle.crowd } : {}),
      calls: vehicle.calls.map((c) => ({ key: c.key, name: c.name, at: c.at, was: observed ? (c.was ?? c.at) : c.at })),
    });
  }
  return { at: nowSec, vehicles };
}
