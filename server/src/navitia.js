// Données PRIM (API Navitia) → le modèle de l'app web.
// Même logique que LigneCore (NavitiaMapper, PathCleaner, Siri) côté iPhone : les deux versions sont
// testées avec les mêmes réponses PRIM enregistrées (Packages/LigneCore/Tests/LigneCoreTests/Fixtures).
import { parisTime } from './prim.js';

const iso = (ms) => (ms === null || ms === undefined ? null : new Date(ms).toISOString());
const time = (text) => iso(parisTime(text));

// --- Géométrie ----------------------------------------------------------------------------------

/** Distance en mètres entre deux points [lat, lon] (haversine). */
export function distance(a, b) {
  const r = 6_371_000;
  const dLat = ((b[0] - a[0]) * Math.PI) / 180;
  const dLon = ((b[1] - a[1]) * Math.PI) / 180;
  const h = Math.sin(dLat / 2) ** 2
    + Math.cos((a[0] * Math.PI) / 180) * Math.cos((b[0] * Math.PI) / 180) * Math.sin(dLon / 2) ** 2;
  return 2 * r * Math.atan2(Math.sqrt(h), Math.sqrt(1 - h));
}

function coord(c) {
  const lat = Number(c?.lat);
  const lon = Number(c?.lon);
  if (!Number.isFinite(lat) || !Number.isFinite(lon) || (lat === 0 && lon === 0)) return null;
  return [lat, lon];
}

/** Projection d'un point sur un segment [a, b] (plan local, comme PolylineMath) : le point le plus proche. */
function projectOnSegment(p, a, b) {
  const k = Math.cos((a[0] * Math.PI) / 180) * 111_320;
  const ax = a[1] * k, ay = a[0] * 110_540, bx = b[1] * k, by = b[0] * 110_540, px = p[1] * k, py = p[0] * 110_540;
  const dx = bx - ax, dy = by - ay;
  const length2 = dx * dx + dy * dy;
  const t = length2 > 0 ? Math.min(1, Math.max(0, ((px - ax) * dx + (py - ay) * dy) / length2)) : 0;
  return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t];
}

// --- Tracés : le chemin le long des voies entre chaque arrêt (comme PathCleaner) ----------------

const PIECE_GAP = 400;
const SNAP = 40;
const BRIDGE = 1500;
const BRIDGE_PENALTY = 1.5;
const STOP_REACH = 300;

class MinHeap {
  constructor() { this.items = []; }
  push(priority, value) {
    const items = this.items;
    items.push([priority, value]);
    let i = items.length - 1;
    while (i > 0) {
      const parent = (i - 1) >> 1;
      if (items[i][0] >= items[parent][0]) break;
      [items[i], items[parent]] = [items[parent], items[i]];
      i = parent;
    }
  }
  pop() {
    const items = this.items;
    if (!items.length) return null;
    const top = items[0];
    const last = items.pop();
    if (items.length) {
      items[0] = last;
      let i = 0;
      for (;;) {
        const l = 2 * i + 1, r = l + 1;
        let smallest = i;
        if (l < items.length && items[l][0] < items[smallest][0]) smallest = l;
        if (r < items.length && items[r][0] < items[smallest][0]) smallest = r;
        if (smallest === i) break;
        [items[i], items[smallest]] = [items[smallest], items[i]];
        i = smallest;
      }
    }
    return top;
  }
}

/** Réseau de voies : morceaux du tracé PRIM, raccords entre morceaux qui se touchent, ponts sur les trous. */
class TrackGraph {
  constructor(points) {
    this.points = points;
    const n = points.length;
    this.edges = Array.from({ length: n }, () => []);
    const ends = new Set([0, n - 1]);
    for (let i = 0; i < n - 1; i++) {
      const d = distance(points[i], points[i + 1]);
      if (d < PIECE_GAP) this.connect(i, i + 1, d);
      else { ends.add(i); ends.add(i + 1); }
    }
    // Morceaux qui se touchent (grille d'environ 50 m pour aller vite).
    const cell = (p) => `${Math.floor(p[0] * 2200)},${Math.floor(p[1] * 1450)}`;
    const grid = new Map();
    points.forEach((p, i) => {
      const key = cell(p);
      if (!grid.has(key)) grid.set(key, []);
      grid.get(key).push(i);
    });
    points.forEach((p, i) => {
      const cx = Math.floor(p[0] * 2200), cy = Math.floor(p[1] * 1450);
      for (let dx = -1; dx <= 1; dx++) {
        for (let dy = -1; dy <= 1; dy++) {
          for (const j of grid.get(`${cx + dx},${cy + dy}`) ?? []) {
            if (j <= i + 1) continue;
            const d = distance(p, points[j]);
            if (d < SNAP) this.connect(i, j, d);
          }
        }
      }
    });
    // Ponts entre les bouts de morceaux proches (trous dans les données).
    const list = [...ends].sort((a, b) => a - b);
    for (let x = 0; x < list.length; x++) {
      for (let y = x + 1; y < list.length; y++) {
        const d = distance(points[list[x]], points[list[y]]);
        if (d < BRIDGE) this.connect(list[x], list[y], d * BRIDGE_PENALTY);
      }
    }
  }

  connect(i, j, cost) {
    this.edges[i].push([j, cost]);
    this.edges[j].push([i, cost]);
  }

  nearest(p) {
    let best = null;
    this.points.forEach((q, i) => {
      const d = distance(p, q);
      if (!best || d < best[1]) best = [i, d];
    });
    return best;
  }

  /** Le point de la voie le plus proche (à moins de STOP_REACH), là où s'arrête vraiment la rame. */
  project(p) {
    let best = null;
    for (let i = 0; i < this.points.length - 1; i++) {
      const a = this.points[i], b = this.points[i + 1];
      if (distance(a, b) >= PIECE_GAP) continue;
      const q = projectOnSegment(p, a, b);
      const d = distance(p, q);
      if (!best || d < best[1]) best = [q, d];
    }
    return best && best[1] <= STOP_REACH ? best[0] : null;
  }

  shortestPath(source, target) {
    const n = this.points.length;
    const dist = new Float64Array(n).fill(Infinity);
    const prev = new Int32Array(n).fill(-1);
    const heap = new MinHeap();
    dist[source] = 0;
    heap.push(0, source);
    for (let next = heap.pop(); next; next = heap.pop()) {
      const [d, u] = next;
      if (u === target) break;
      if (d > dist[u]) continue;
      for (const [v, cost] of this.edges[u]) {
        const nd = d + cost;
        if (nd < dist[v]) { dist[v] = nd; prev[v] = u; heap.push(nd, v); }
      }
    }
    if (!Number.isFinite(dist[target])) return null;
    const path = [target];
    while (path[path.length - 1] !== source) path.push(prev[path[path.length - 1]]);
    return { indices: path.reverse(), length: dist[target] };
  }

  route(a, b) {
    const start = this.nearest(a), end = this.nearest(b);
    if (!start || !end || start[1] > STOP_REACH || end[1] > STOP_REACH || start[0] === end[0]) return null;
    const found = this.shortestPath(start[0], end[0]);
    // Un détour démesuré veut dire que les données ne relient pas vraiment ces arrêts.
    if (!found || found.length > distance(a, b) * 3 + 1000) return null;
    return found.indices.map((i) => this.points[i]);
  }
}

/** Le tracé réel d'une section ferrée à partir de la géométrie PRIM (souvent en morceaux, dans le désordre). */
export function cleanTrack(path, stops) {
  if (stops.length < 2) return path;
  if (path.length < 2) return stops;
  const graph = new TrackGraph(path);
  const onTrack = stops.map((s) => graph.project(s) ?? s);
  const result = [onTrack[0]];
  for (let k = 0; k < stops.length - 1; k++) {
    const segment = graph.route(stops[k], stops[k + 1]);
    if (segment) {
      // Le sommet le plus proche de l'arrêt peut être juste derrière lui : pas de retour en arrière.
      if (segment.length >= 2 && distance(onTrack[k], segment[1]) < distance(segment[0], segment[1])) segment.shift();
      if (segment.length >= 2
        && distance(onTrack[k + 1], segment[segment.length - 2]) < distance(segment[segment.length - 1], segment[segment.length - 2])) {
        segment.pop();
      }
      result.push(...segment);
    }
    result.push(onTrack[k + 1]);
  }
  const out = [];
  for (const p of result) if (!out.length || distance(out[out.length - 1], p) > 1) out.push(p);
  return out.map(([lat, lon]) => [Math.round(lat * 1e6) / 1e6, Math.round(lon * 1e6) / 1e6]);
}

// --- Lignes ---------------------------------------------------------------------------------------

export function transitMode(commercial, physical) {
  const value = String(commercial ?? physical ?? '').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase();
  if (value.includes('metro')) return 'metro';
  if (value.includes('rer')) return 'rer';
  if (value.includes('tram')) return 'tram';
  if (value.includes('bus') || value.includes('noctilien') || value.includes('navette')) return 'bus';
  if (value.includes('train') || value.includes('transilien') || value === 'ter') return 'train';
  if (value.includes('cable') || value.includes('funiculaire')) return 'cable';
  return 'other';
}

export function hex(value) {
  let text = String(value ?? '').trim();
  if (text.startsWith('#')) text = text.slice(1);
  return /^[0-9a-fA-F]{6}$/.test(text) ? text.toUpperCase() : null;
}

/** Texte noir ou blanc, le plus lisible sur la couleur de la ligne. */
export function readableText(background) {
  const value = parseInt(background, 16);
  const channel = (c) => (c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);
  const r = channel(((value >> 16) & 255) / 255), g = channel(((value >> 8) & 255) / 255), b = channel((value & 255) / 255);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b > 0.35 ? '141414' : 'FFFFFF';
}

const words = (text) => new Set(String(text).normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase()
  .split(/[^a-z0-9]+/).filter(Boolean));

/** « Métro 9 », « RER A », « Tram T3a », « Noctilien N01 »… comme LineInfo.displayName. */
export function displayName({ mode, code, modeName }) {
  switch (mode) {
    case 'metro': return `Métro ${code}`;
    case 'rer': return `RER ${code}`;
    case 'tram': return code.toUpperCase().startsWith('T') ? `Tram ${code}` : `Tram T${code}`;
    case 'bus': return /noctilien/i.test(modeName) ? `Noctilien ${code}` : `Bus ${code}`;
    default: {
      // Navettes (CDGVAL, Orlyval…) : le code se suffit, le nom du mode le répète souvent.
      const codeWords = words(code);
      const modeWords = words(modeName);
      if (codeWords.size && [...codeWords].every((w) => modeWords.has(w))) return code;
      return `${modeName} ${code}`.trim();
    }
  }
}

/** Nom d'arrêt sans la commune : « Havre-Caumartin (Paris) » → « Havre-Caumartin ». */
export function shortName(name) {
  const text = String(name ?? '');
  const cut = text.lastIndexOf(' (');
  return cut >= 0 && text.endsWith(')') ? text.slice(0, cut) : text;
}

/** Direction sans la commune entre parenthèses : « Pont de Sèvres ». */
export function shortDirection(direction) {
  const text = String(direction ?? '');
  const cut = text.indexOf(' (');
  return cut >= 0 ? text.slice(0, cut) : text;
}

export function line(d, lineId = null) {
  const mode = transitMode(d.commercial_mode, d.physical_mode);
  const color = hex(d.color) ?? '8A93A3';
  const info = {
    id: lineId,
    code: d.code ?? d.label ?? d.name ?? '?',
    mode,
    modeName: d.commercial_mode ?? d.physical_mode ?? '',
    color,
    textColor: hex(d.text_color) ?? readableText(color),
    direction: d.direction ?? d.headsign ?? '',
    headsign: d.headsign ?? null,
    network: d.network ?? null,
  };
  info.name = displayName(info);
  return info;
}

// --- Lieux ----------------------------------------------------------------------------------------

export function place(p) {
  const kinds = { stop_area: 'stopArea', stop_point: 'stopPoint', address: 'address', poi: 'poi', administrative_region: 'city' };
  const kind = kinds[p.embedded_type] ?? 'other';
  const inner = p[p.embedded_type] ?? {};
  const point = coord(inner.coord);
  const stopKind = kind === 'stopArea' || kind === 'stopPoint';
  return {
    id: p.id,
    name: stopKind ? (inner.name ?? p.name) : p.name,
    label: stopKind || kind === 'city' ? p.name : (inner.label ?? p.name),
    kind,
    lat: point?.[0] ?? null,
    lon: point?.[1] ?? null,
  };
}

/** Valeur `from`/`to` pour Navitia : un identifiant d'arrêt ou de lieu, sinon « lon;lat ». */
export function navitiaPlace(value) {
  const text = String(value ?? '').trim();
  if (/^(stop_area|stop_point|poi|address|admin):[A-Za-z0-9:_.\-;]+$/.test(text)) return text;
  const match = /^(-?\d{1,3}(?:\.\d+)?),(-?\d{1,3}(?:\.\d+)?)$/.exec(text);
  if (!match) return null;
  const lat = Number(match[1]), lon = Number(match[2]);
  if (Math.abs(lat) > 90 || Math.abs(lon) > 180) return null;
  return `${lon.toFixed(6)};${lat.toFixed(6)}`;
}

// --- Itinéraires ----------------------------------------------------------------------------------

function stop(s) {
  const arrival = time(s.arrival_date_time ?? s.departure_date_time);
  const departure = time(s.departure_date_time ?? s.arrival_date_time);
  if (!arrival || !departure) return null;
  const point = coord(s.stop_point?.coord);
  return {
    id: s.stop_point?.id,
    name: s.stop_point?.name ?? '',
    lat: point?.[0] ?? null,
    lon: point?.[1] ?? null,
    arrival,
    departure,
    baseArrival: time(s.base_arrival_date_time),
    baseDeparture: time(s.base_departure_date_time),
  };
}

const LEG_KINDS = {
  public_transport: 'transit', on_demand_transport: 'transit', transfer: 'transfer', waiting: 'wait',
  street_network: 'walk', crow_fly: 'walk', park: 'walk', leave_parking: 'walk',
};

export function leg(s, index) {
  const departure = time(s.departure_date_time);
  const arrival = time(s.arrival_date_time);
  const kind = LEG_KINDS[s.type];
  if (!departure || !arrival || !kind) return null;
  const links = s.links ?? [];
  const lineId = links.find((l) => l.type === 'line')?.id ?? null;
  const stops = (s.stop_date_times ?? []).map(stop).filter(Boolean);
  const raw = (s.geojson?.coordinates ?? []).filter((c) => c.length >= 2).map((c) => [c[1], c[0]]);
  const stopPoints = stops.filter((x) => x.lat !== null).map((x) => [x.lat, x.lon]);
  const info = kind === 'transit' && s.display_informations ? line(s.display_informations, lineId) : null;
  let path;
  if (kind === 'transit' && info?.mode === 'bus') {
    // Bus : le tracé PRIM suit déjà les rues ; le nettoyage pensé pour les voies ferrées l'abîmerait.
    path = raw.length >= 2 ? raw : stopPoints;
  } else if (kind === 'transit') {
    path = cleanTrack(raw, stopPoints);
  } else {
    path = raw;
  }
  const trip = String(s.display_informations?.trip_short_name ?? '').trim();
  return {
    id: s.id ?? `section-${index}`,
    kind,
    departure,
    arrival,
    duration: Math.round((Date.parse(arrival) - Date.parse(departure)) / 1000),
    from: s.from ? place(s.from) : null,
    to: s.to ? place(s.to) : null,
    line: info,
    stops,
    path,
    instructions: (s.path ?? []).map((p) => p.instruction).filter(Boolean),
    realtime: s.data_freshness === 'realtime' || s.data_freshness === 'adapted_schedule',
    vehicleJourneyId: kind === 'transit' ? (links.find((l) => l.type === 'vehicle_journey')?.id ?? null) : null,
    tripName: kind === 'transit' && trip ? trip : null,
  };
}

export function journey(j, index) {
  const departure = time(j.departure_date_time);
  const arrival = time(j.arrival_date_time);
  if (!departure || !arrival) return null;
  const legs = (j.sections ?? []).map(leg).filter(Boolean);
  let fareCents = null;
  if (j.fare?.found && j.fare.total?.value !== undefined) {
    const value = Number(j.fare.total.value);
    if (Number.isFinite(value)) fareCents = j.fare.total.currency === 'centime' ? Math.round(value) : Math.round(value * 100);
  }
  const transit = legs.filter((l) => l.kind === 'transit');
  return {
    id: `${j.departure_date_time}-${j.arrival_date_time}-${index}`,
    departure,
    arrival,
    duration: Math.round((Date.parse(arrival) - Date.parse(departure)) / 1000),
    transfers: j.nb_transfers ?? Math.max(0, transit.length - 1),
    walking: j.durations?.walking ?? 0,
    fareCents,
    status: j.status || null,
    co2: j.co2_emission?.value ?? null,
    legs,
  };
}

/** Un trajet entièrement à pied n'est proposé que s'il reste raisonnable (40 min max). */
export function worthShowing(j) {
  if (j.legs.some((l) => l.kind === 'transit')) return true;
  return j.duration > 0 && j.duration <= 40 * 60;
}

export function journeys(response) {
  return (response?.journeys ?? []).map(journey).filter(Boolean).filter(worthShowing);
}

/**
 * Plus de solutions qu'une recherche PRIM : les lignes à écarter tour à tour pour en voir d'autres (celle où l'on passe
 * le plus de temps dans la solution arrivée le plus tôt, puis la première prise), deux au plus.
 */
export function linesToAvoid(list, alreadyAvoided = []) {
  const withTransit = list.filter((j) => j.legs.some((l) => l.kind === 'transit'));
  if (!withTransit.length) return [];
  const best = withTransit.reduce((a, b) => (Date.parse(b.arrival) < Date.parse(a.arrival) ? b : a));
  const transit = best.legs.filter((l) => l.kind === 'transit' && l.line?.id);
  const longest = transit.reduce((a, b) => (!a || b.duration > a.duration ? b : a), null)?.line?.id;
  const first = transit[0]?.line?.id;
  return [...new Set([longest, first].filter(Boolean))].filter((id) => !alreadyAvoided.includes(id));
}

function routeKey(j) {
  return j.legs.filter((l) => l.kind === 'transit')
    .map((l) => `${l.line?.id ?? l.line?.code ?? ''}@${(l.stops[0]?.name ?? '').toLowerCase()}`).join('>');
}

function sameJourney(a, b) {
  if (routeKey(a) !== routeKey(b) || Math.abs(Date.parse(a.arrival) - Date.parse(b.arrival)) >= 60_000) return false;
  const ta = a.legs.filter((l) => l.kind === 'transit');
  const tb = b.legs.filter((l) => l.kind === 'transit');
  return ta.every((l, i) => Math.abs(Date.parse(l.departure) - Date.parse(tb[i].departure)) < 60_000);
}

/** Fusion sans doublon, dans l'ordre des recherches ; identifiants rendus uniques (PRIM numérote chaque réponse depuis 0). */
export function mergeJourneys(groups, limit = 16) {
  const kept = [];
  groups.forEach((group, g) => {
    for (const j of group) {
      if (kept.length >= limit || kept.some((k) => sameJourney(k, j))) continue;
      kept.push(kept.some((k) => k.id === j.id) ? { ...j, id: `${j.id}-${g}` } : j);
    }
  });
  return kept;
}

// --- Passages, voies ------------------------------------------------------------------------------

function passage(d, arrival) {
  const sdt = d.stop_date_time ?? {};
  const when = time(arrival ? (sdt.arrival_date_time ?? sdt.departure_date_time) : sdt.departure_date_time);
  if (!when) return null;
  const info = line(d.display_informations ?? {}, d.route?.line?.id ?? null);
  const trip = String(d.display_informations?.trip_short_name ?? '').trim();
  return {
    time: when,
    baseTime: time(arrival ? (sdt.base_arrival_date_time ?? sdt.base_departure_date_time) : sdt.base_departure_date_time),
    direction: shortDirection(info.direction),
    line: info,
    stopPointId: d.stop_point?.id ?? null,
    stopName: d.stop_point?.name ?? null,
    realtime: sdt.data_freshness === 'realtime' || sdt.data_freshness === 'adapted_schedule',
    vehicleJourneyId: (d.links ?? []).find((l) => l.type === 'vehicle_journey')?.id ?? null,
    tripName: trip || null,
    platform: null,
    mission: null,
  };
}

export const departure = (d) => passage(d, false);
export const arrival = (d) => passage(d, true);

const siriText = (value) => {
  if (value === null || value === undefined) return null;
  if (typeof value === 'string') return value;
  if (Array.isArray(value)) return value.map((v) => v?.value).find(Boolean) ?? null;
  return value.value ?? null;
};

/** « stop_point:IDFM:473924 » → « STIF:StopPoint:Q:473924: » (API SIRI « Prochains passages »). */
export function monitoringRef(stopPointId) {
  const match = /^stop_point:IDFM:(\d+)$/.exec(String(stopPointId ?? ''));
  return match ? `STIF:StopPoint:Q:${match[1]}:` : null;
}

/** Voies et missions annoncées par SIRI. */
export function siriDepartures(envelope) {
  const deliveries = envelope?.Siri?.ServiceDelivery?.StopMonitoringDelivery ?? [];
  const out = [];
  for (const delivery of deliveries) {
    for (const visit of delivery.MonitoredStopVisit ?? []) {
      const journeyInfo = visit.MonitoredVehicleJourney;
      const call = journeyInfo?.MonitoredCall;
      if (!call) continue;
      const parse = (v) => (v ? Date.parse(v) : NaN);
      const when = [call.ExpectedDepartureTime, call.AimedDepartureTime, call.ExpectedArrivalTime, call.AimedArrivalTime]
        .map(parse).find((t) => Number.isFinite(t));
      if (when === undefined) continue;
      const base = [call.AimedDepartureTime, call.AimedArrivalTime].map(parse).find((t) => Number.isFinite(t));
      const direction = siriText(call.DestinationDisplay) ?? siriText(journeyInfo.DestinationName) ?? siriText(journeyInfo.DirectionName) ?? '';
      const note = siriText(journeyInfo.JourneyNote) ?? siriText(journeyInfo.VehicleJourneyName);
      const platform = (siriText(call.DeparturePlatformName) ?? siriText(call.ArrivalPlatformName) ?? '').trim();
      const ref = /C\d{5}/.exec(siriText(journeyInfo.LineRef) ?? '');
      out.push({
        time: iso(when),
        baseTime: base === undefined ? null : iso(base),
        lineId: ref ? `line:IDFM:${ref[0]}` : null,
        direction,
        realtime: Boolean(call.ExpectedDepartureTime || call.ExpectedArrivalTime),
        platform: platform && platform !== '-' ? platform : null,
        mission: note && /^[A-Z]{4}$/.test(note) ? note : null,
      });
    }
  }
  return out;
}

export function fold(text) {
  return shortDirection(text).normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().trim();
}

function sameWay(a, b) {
  const x = fold(a), y = fold(b);
  if (!x || !y) return false;
  return x === y || x.includes(y) || y.includes(x);
}

/**
 * Ajoute aux passages Navitia la voie et la mission trouvées dans SIRI pour le même train : même sens
 * de préférence, à 90 s près (à un arrêt partagé, le train d'en face passe souvent à la même heure),
 * sinon seulement un train à 30 s près.
 */
export function enrichPlatforms(departures, hints) {
  const gap = (hint, reference) => Math.abs(Date.parse(hint.baseTime ?? hint.time) - reference);
  return departures.map((d) => {
    const reference = Date.parse(d.baseTime ?? d.time);
    const candidates = hints.filter((h) => (h.platform || h.mission) && (!h.lineId || !d.line.id || h.lineId === d.line.id));
    const same = candidates.filter((h) => sameWay(h.direction, d.direction));
    const pool = same.length ? same : candidates;
    let best = null;
    for (const hint of pool) if (!best || gap(hint, reference) < gap(best, reference)) best = hint;
    if (!best || gap(best, reference) > (same.length ? 90_000 : 30_000)) return d;
    return { ...d, platform: d.platform ?? best.platform, mission: d.mission ?? best.mission };
  });
}

// --- Trafic ---------------------------------------------------------------------------------------

function plain(text) {
  return String(text ?? '').replace(/<[^>]+>/g, ' ').replace(/&nbsp;/g, ' ').replace(/&#39;|&apos;/g, "'")
    .replace(/&amp;/g, '&').replace(/\s+/g, ' ').trim();
}

function disruptionTitle(disruption) {
  const messages = disruption.messages ?? [];
  const chosen = messages.find((m) => m.channel?.name?.toLowerCase() === 'titre')
    ?? messages.find((m) => m.channel?.content_type === 'text/plain')
    ?? messages[0];
  return plain(chosen?.text) || null;
}

const LEVELS = { normal: 0, disrupted: 1, blocked: 2 };

function levelOf(effect) {
  if (effect === 'NO_SERVICE') return 'blocked';
  if (!effect || ['UNKNOWN_EFFECT', 'OTHER_EFFECT', 'ADDITIONAL_SERVICE'].includes(effect)) return 'normal';
  return 'disrupted';
}

/** État de chaque ligne : seules les perturbations actives au niveau de la ligne comptent. */
export function statuses(response, fallbackMode) {
  const disruptions = new Map((response?.disruptions ?? []).map((d) => [d.id, d]));
  return (response?.lines ?? []).map((raw) => {
    const active = (raw.links ?? []).filter((l) => l.type === 'disruption')
      .map((l) => disruptions.get(l.id)).filter((d) => d && d.status === 'active');
    let level = 'normal';
    for (const d of active) {
      const l = levelOf(d.severity?.effect);
      if (LEVELS[l] > LEVELS[level]) level = l;
    }
    const messages = [...new Set(active.map(disruptionTitle).filter(Boolean))];
    const parsed = transitMode(raw.commercial_mode?.name);
    const color = hex(raw.color) ?? '8A93A3';
    const info = {
      id: raw.id,
      code: raw.code ?? raw.name ?? '?',
      mode: parsed === 'other' ? fallbackMode : parsed,
      modeName: raw.commercial_mode?.name ?? '',
      color,
      textColor: hex(raw.text_color) ?? readableText(color),
      direction: '',
    };
    info.name = displayName(info);
    return { line: info, level, messages };
  });
}

const MODE_RANK = { metro: 0, rer: 1, train: 2, tram: 3 };

/** Métro puis RER, train, tram, dans l'ordre des numéros (3, 3B, 4…). */
export function sortStatuses(list) {
  return [...list].sort((a, b) => {
    const rank = (MODE_RANK[a.line.mode] ?? 4) - (MODE_RANK[b.line.mode] ?? 4);
    return rank || a.line.code.localeCompare(b.line.code, 'fr', { numeric: true });
  });
}
