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
/** Pas de temps de la trajectoire envoyée (s) et horizon (s) : l'app suit le véhicule sans attendre. */
export const STEP = 10;
export const HORIZON = 180;
/** Un arrêt à plus de cette distance du tracé n'est pas sur ce tracé (m). */
const MAX_OFFSET = 250;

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

  /** [lon, lat] du point à `s` mètres du début du tracé. */
  at(s) {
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
    const x = this.x[low] + t * (this.x[high] - this.x[low]);
    const y = this.y[low] + t * (this.y[high] - this.y[low]);
    return [x / KX, y / KY];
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
        for (const hit of part.project(stop.x, stop.y)) stop.on.push({ part: index, s: hit.s, d: hit.d });
      });
    }
    return stop;
  }
}

/**
 * Le passage de `stop` sur le tracé `part`, juste après (sign = 1) ou juste avant (sign = -1) la position `s`,
 * sans détour (au plus 1,8 fois la distance à vol d'oiseau, plus 400 m) ; null s'il n'y en a pas.
 */
function follow(stop, part, s, sign, straight) {
  let best = null;
  for (const hit of stop.on) {
    if (hit.part !== part) continue;
    const arc = (hit.s - s) * sign;
    if (arc <= 0 || arc > straight * 1.8 + 400) continue;
    if (!best || arc < best.arc) best = { s: hit.s, d: hit.d, arc, extra: arc - straight };
  }
  return best;
}

/** Heure (ms) d'un passage : estimée, sinon prévue ; départ, sinon arrivée. */
function callTime(call) {
  for (const field of ['ExpectedDepartureTime', 'ExpectedArrivalTime', 'AimedDepartureTime', 'AimedArrivalTime']) {
    const value = Date.parse(call?.[field] ?? '');
    if (Number.isFinite(value)) return value;
  }
  return null;
}

function aimedTime(call) {
  const value = Date.parse(call?.AimedDepartureTime ?? call?.AimedArrivalTime ?? '');
  return Number.isFinite(value) ? value : null;
}

/**
 * Suit les courses d'une réponse globale à l'autre, et place chaque véhicule sur sa ligne.
 * Garde, pour chaque course, le dernier arrêt passé : il sert de point de départ entre deux arrêts.
 */
export class VehicleTracker {
  constructor(network) {
    this.network = network;
    this.memory = new Map();
  }

  setNetwork(network) {
    this.network = network;
    this.memory.clear();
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
    const stats = { journeys: journeys.length, placed: 0, unknownLine: 0, noShape: 0, notRunning: 0 };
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
        calls.push({ key, t, aimed: aimedTime(call), origin: !call.ExpectedArrivalTime && !call.AimedArrivalTime });
      }
      // Les arrêts d'une course RATP ne viennent pas dans l'ordre des heures : on les remet dans l'ordre.
      calls.sort((a, b) => a.t - b.t);
      const memory = this.memory.get(id) ?? { last: null, calls: [] };
      // Les arrêts de la réponse précédente qui ont disparu sont passés : le plus récent sert de départ.
      const current = new Set(calls.map((c) => c.key));
      for (const old of memory.calls) {
        if (!current.has(old.key) && old.t <= now + 30_000 && (!memory.last || old.t >= memory.last.t)) memory.last = { key: old.key, t: Math.min(old.t, now) };
      }
      memory.calls = calls;
      memory.at = now;
      this.memory.set(id, memory);
      const vehicle = this.place(id, code, line, journey, calls, memory.last, now);
      if (vehicle) {
        vehicles.push(vehicle);
        stats.placed += 1;
      } else {
        stats.notRunning += 1;
      }
    }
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
   * passé). `room` : la distance à parcourir avant le prochain arrêt, quand le dernier arrêt n'est pas connu.
   */
  choosePart(next, ahead, behind, room = 0) {
    let best = null;
    for (const hit of next.stop.on) {
      let score = hit.d + Math.max(0, room - hit.s) * 0.1;
      let consistent = 0;
      let rejected = false;
      for (const [ref, sign] of [[ahead, 1], [behind, -1]]) {
        if (!ref?.stop?.on?.length) continue;
        const other = follow(ref.stop, hit.part, hit.s, sign, Math.hypot(ref.stop.x - next.stop.x, ref.stop.y - next.stop.y));
        if (!other) {
          // Sur ce tracé sans passer au bon endroit dans le bon sens : ce n'est pas le parcours de la course.
          if (ref.stop.on.some((o) => o.part === hit.part)) rejected = true;
          else score += 300;
          continue;
        }
        consistent += 1;
        score += other.d + 0.05 * other.extra;
      }
      if (rejected || ((ahead?.stop?.on?.length || behind?.stop?.on?.length) && !consistent)) continue;
      if (!best || score < best.score) best = { part: hit.part, s: hit.s, score };
    }
    return best;
  }

  /** Le véhicule d'une course, placé sur sa ligne avec sa trajectoire, ou null s'il ne roule pas. */
  place(id, code, line, journey, calls, last, now) {
    const network = this.network;
    // Les passages à venir (et au plus une minute de retard sur une heure déjà passée).
    const upcoming = calls.filter((c) => c.t >= now - 60_000);
    if (!upcoming.length) return null;
    const next = upcoming.find((c) => c.t >= now) ?? upcoming[upcoming.length - 1];
    // Pas encore en service : départ du terminus dans plus de 10 minutes, ou premier passage dans plus de 20.
    if (next.origin && next.t - now > 600_000) return null;
    if (next.t - now > 1_200_000) return null;

    const withStop = (a) => ({ ...a, stop: network.stop(code, a.key) });
    const future = upcoming.filter((c) => c.t >= next.t).map(withStop).filter((a) => a.stop?.on?.length);
    if (!future.length) return null;
    const first = future[0];
    const behind = last && last.t <= now && !upcoming.some((c) => c.key === last.key) ? withStop({ ...last, past: true }) : null;
    const room = behind?.stop?.on?.length ? 0 : ((SPEEDS[line.mode] ?? 6) * Math.max(0, first.t - now)) / 1000;
    // Le sens : vers le terminus de la course (par son identifiant, puis par son nom), le plus sûr (la RATP mêle
    // parfois les prévisions de deux rames) ; sinon vers l'arrêt suivant.
    const destinations = [stopKeyFromRef(text(journey.DestinationRef)), ...network.stopsNamed(code, text(journey.DestinationName))]
      .filter((k, i, all) => k && k !== first.key && all.indexOf(k) === i)
      .map((key) => withStop({ key }))
      .filter((a) => a.stop?.on?.length);
    let chosen = null;
    for (const ahead of [...destinations, future[1], null]) {
      if (ahead === undefined) continue;
      chosen = this.choosePart(first, ahead, behind, room);
      if (chosen) break;
    }
    if (!chosen) return null;
    const part = network.parts.get(code)[chosen.part];

    // Points de passage (distance le long du tracé, heure) dans le sens du tracé, sans retour en arrière ni détour.
    const points = [];
    if (behind?.stop?.on?.length) {
      const back = follow(behind.stop, chosen.part, chosen.s, -1, Math.hypot(behind.stop.x - first.stop.x, behind.stop.y - first.stop.y));
      if (back && behind.t < first.t) points.push({ s: back.s, t: behind.t });
    }
    points.push({ s: chosen.s, t: first.t, x: first.stop.x, y: first.stop.y });
    for (const anchor of future.slice(1)) {
      const previous = points[points.length - 1];
      const hit = follow(anchor.stop, chosen.part, previous.s, 1, Math.hypot(anchor.stop.x - previous.x, anchor.stop.y - previous.y));
      if (!hit || anchor.t < previous.t) continue;
      points.push({ s: hit.s, t: anchor.t, x: anchor.stop.x, y: anchor.stop.y });
    }
    if (points[0].t > now) {
      // Pas de dernier arrêt connu : on remonte le tracé depuis le prochain arrêt, à la vitesse de la course
      // (d'après les deux prochains passages) ou à une vitesse typique. Au terminus, le véhicule attend à quai.
      const [a, b] = points;
      let speed = SPEEDS[line.mode] ?? 6;
      if (b && b.t > a.t) speed = Math.max(speed * 0.4, Math.min(speed * 2.5, (b.s - a.s) / ((b.t - a.t) / 1000)));
      if (next.origin) {
        points.unshift({ s: a.s, t: now });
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

    // Après le dernier passage connu : 20 s d'arrêt, puis le véhicule repart vers son terminus (ou la fin du
    // tracé) à vitesse typique, pour ne pas rester figé jusqu'à la réponse suivante.
    {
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
        const departs = lastPoint.t + 20_000;
        points.push({ s: lastPoint.s, t: departs }, { s: end, t: departs + ((end - lastPoint.s) / speed) * 1000 });
      }
    }

    // La trajectoire : une position toutes les 10 s pendant 3 minutes.
    const t0 = Math.floor(now / 1000 / STEP) * STEP;
    const p = [];
    for (let k = 0; k * STEP <= HORIZON; k++) {
      const t = (t0 + k * STEP) * 1000;
      let s = points[points.length - 1].s;
      if (t <= points[0].t) s = points[0].s;
      else {
        for (let i = 1; i < points.length; i++) {
          if (t <= points[i].t) {
            const a = points[i - 1];
            const b = points[i];
            s = b.t > a.t ? a.s + ((b.s - a.s) * (t - a.t)) / (b.t - a.t) : b.s;
            break;
          }
        }
      }
      const [lon, lat] = part.at(s);
      p.push(Math.round(lon * 1e5) / 1e5, Math.round(lat * 1e5) / 1e5);
    }
    return {
      id,
      line: code,
      mode: line.mode,
      dest: text(journey.DestinationName) || text(journey.DirectionName),
      next: first.stop.name,
      nextAt: Math.round(first.t / 1000),
      delay: first.aimed ? Math.round((first.t - first.aimed) / 1000) : null,
      t0,
      p,
      calls: upcoming.filter((c) => c.t >= next.t).slice(0, 12).map((c) => ({
        name: network.stops.get(code)?.get(c.key)?.name ?? '',
        at: Math.round(c.t / 1000),
        delay: c.aimed ? Math.round((c.t - c.aimed) / 1000) : null,
      })),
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
 */
export function queryVehicles(snapshot, { bbox, modes = null, nowSec = Math.round(Date.now() / 1000), limit = 500, horizon = null } = {}) {
  const [west, south, east, north] = bbox;
  const found = [];
  for (const vehicle of snapshot?.vehicles ?? []) {
    if (modes && !modes.has(vehicle.mode)) continue;
    const position = positionAt(vehicle, nowSec);
    if (!position) continue;
    const [lon, lat] = position;
    if (lon < west || lon > east || lat < south || lat > north) continue;
    found.push(vehicle);
  }
  found.sort((a, b) => (PRIORITY[a.mode] ?? 4) - (PRIORITY[b.mode] ?? 4));
  const kept = found.slice(0, limit);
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
    };
  });
  return { at: nowSec, step: STEP, truncated: found.length > kept.length, lines, vehicles };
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
export function vehicleDetail(snapshot, id) {
  const vehicle = snapshot?.vehicles?.find((v) => v.id === id);
  if (!vehicle) return null;
  const line = snapshot.lines?.[vehicle.line];
  return {
    id: vehicle.id,
    line: { id: vehicle.line, ...(line ?? {}) },
    dest: vehicle.dest,
    delay: vehicle.delay,
    calls: vehicle.calls,
  };
}
