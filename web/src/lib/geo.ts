// Calculs sur des tracés (listes de points [lat, lon]) à l'échelle d'une ville : une projection plane
// locale suffit largement en Île-de-France. Même logique que PolylineMath côté iPhone.
import type { LatLon } from './types.ts';

const RADIUS = 6_371_000;
const rad = (deg: number) => (deg * Math.PI) / 180;

/** Distance en mètres entre deux points. */
export function distance(a: LatLon, b: LatLon): number {
  const dLat = rad(b[0] - a[0]);
  const dLon = rad(b[1] - a[1]);
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(rad(a[0])) * Math.cos(rad(b[0])) * Math.sin(dLon / 2) ** 2;
  return 2 * RADIUS * Math.atan2(Math.sqrt(h), Math.sqrt(1 - h));
}

/** Cap de a vers b, en degrés depuis le nord (0–360). */
export function bearing(a: LatLon, b: LatLon): number {
  const y = Math.sin(rad(b[1] - a[1])) * Math.cos(rad(b[0]));
  const x = Math.cos(rad(a[0])) * Math.sin(rad(b[0])) - Math.sin(rad(a[0])) * Math.cos(rad(b[0])) * Math.cos(rad(b[1] - a[1]));
  return ((Math.atan2(y, x) * 180) / Math.PI + 360) % 360;
}

/** Écart entre deux caps (0–180). */
export const headingGap = (a: number, b: number) => Math.abs(((a - b + 540) % 360) - 180);

function planar(c: LatLon, refLatitude: number): [number, number] {
  return [c[1] * Math.cos(rad(refLatitude)) * 111_320, c[0] * 110_540];
}

/** Distances cumulées (en mètres) depuis le premier point. */
export function cumulative(points: LatLon[]): number[] {
  const result: number[] = points.length ? [0] : [];
  for (let i = 1; i < points.length; i++) result.push(result[i - 1] + distance(points[i - 1], points[i]));
  return result;
}

/** Distance le long du tracé du point le plus proche de `point`. */
export function project(point: LatLon, points: LatLon[], cum = cumulative(points)): number {
  if (points.length < 2) return 0;
  const ref = points[0][0];
  const p = planar(point, ref);
  let best = Infinity;
  let along = 0;
  let a = planar(points[0], ref);
  for (let i = 0; i < points.length - 1; i++) {
    const b = planar(points[i + 1], ref);
    const dx = b[0] - a[0], dy = b[1] - a[1];
    const length2 = dx * dx + dy * dy;
    const t = length2 > 0 ? Math.min(1, Math.max(0, ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / length2)) : 0;
    const qx = a[0] + t * dx, qy = a[1] + t * dy;
    const d = (p[0] - qx) ** 2 + (p[1] - qy) ** 2;
    if (d < best) {
      best = d;
      along = cum[i] + t * (cum[i + 1] - cum[i]);
    }
    a = b;
  }
  return along;
}

/** Point situé à `at` mètres du début du tracé. */
export function pointAt(points: LatLon[], at: number, cum = cumulative(points)): LatLon | null {
  if (!points.length) return null;
  const total = cum.at(-1) ?? 0;
  if (points.length < 2 || total <= 0) return points[0];
  const d = Math.min(total, Math.max(0, at));
  let i = 0;
  while (i < points.length - 2 && cum[i + 1] < d) i++;
  const span = cum[i + 1] - cum[i];
  const t = span > 0 ? (d - cum[i]) / span : 0;
  return [points[i][0] + (points[i + 1][0] - points[i][0]) * t, points[i][1] + (points[i + 1][1] - points[i][1]) * t];
}

/** Un segment plus long, sans point entre ses deux bouts, n'est pas la voie : une ligne droite tirée d'une gare
 * desservie à la suivante, faute de vraie géométrie (RER et trains SNCF chez PRIM). Comme `PolylineMath.coarseSegment`. */
export const COARSE_SEGMENT = 1000;

/** Longueur du segment du tracé où tombe `along` (le plus long des deux sur un sommet). */
export function segmentLength(along: number, cum: number[]): number {
  let longest = 0;
  for (let i = 0; i < cum.length - 1; i++) {
    if (cum[i] - 1 <= along && along <= cum[i + 1] + 1) longest = Math.max(longest, cum[i + 1] - cum[i]);
  }
  return longest;
}

/** Où tombe une position par rapport à un tracé : projection (`along`), écart, longueur du segment touché. */
export interface TrackFit {
  along: number;
  offset: number;
  segmentLength: number;
  /** Vrai si la projection tombe sur une ligne droite tirée entre deux gares lointaines. */
  coarse: boolean;
}

export function fit(position: LatLon, track: LatLon[], cum = cumulative(track)): TrackFit | null {
  if (track.length < 2 || cum.length !== track.length) return null;
  const along = project(position, track, cum);
  const nearest = pointAt(track, along, cum);
  if (!nearest) return null;
  const length = segmentLength(along, cum);
  return { along, offset: distance(position, nearest), segmentLength: length, coarse: length >= COARSE_SEGMENT };
}

/** L'écart toléré pour croire la position sur la voie : `tolerance` sur un vrai tracé ; sur une ligne droite tirée
 * faute de géométrie, la vraie voie s'en écarte jusqu'au quart de sa longueur (5 km au plus). */
export function allowance(f: TrackFit, tolerance: number): number {
  return f.coarse ? Math.max(tolerance, Math.min(5000, f.segmentLength * 0.25)) : tolerance;
}

/** Point situé à une fraction de la longueur du tracé. */
export function pointAtFraction(points: LatLon[], fraction: number): LatLon | null {
  const cum = cumulative(points);
  return pointAt(points, (cum.at(-1) ?? 0) * Math.min(1, Math.max(0, fraction)), cum);
}

/** Position entre deux arrêts, en suivant le tracé quand il existe. */
export function interpolate(path: LatLon[], a: LatLon | null, b: LatLon | null, fraction: number): LatLon | null {
  const f = Math.min(1, Math.max(0, fraction));
  if (path.length >= 2 && a && b) {
    const cum = cumulative(path);
    const da = project(a, path, cum);
    const db = project(b, path, cum);
    return pointAt(path, da + (db - da) * f, cum);
  }
  if (!a) return b;
  if (!b) return a;
  return [a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f];
}

/** Distance (m) entre un point et le tracé. */
export function distanceToPath(point: LatLon, path: LatLon[]): number {
  if (path.length < 2) return path[0] ? distance(point, path[0]) : Infinity;
  const cum = cumulative(path);
  const nearest = pointAt(path, project(point, path, cum), cum);
  return nearest ? distance(point, nearest) : Infinity;
}

/** Sens du tracé là où se trouve `position` (pour orienter la rame à l'écran), en degrés. */
export function directionAt(position: LatLon, path: LatLon[], span = 40): number | null {
  if (path.length < 2) return null;
  const cum = cumulative(path);
  const total = cum.at(-1) ?? 0;
  if (total < 2) return null;
  const along = project(position, path, cum);
  const start = Math.max(0, Math.min(total - span, along - span / 2));
  const end = Math.min(total, start + span);
  const a = pointAt(path, start, cum), b = pointAt(path, end, cum);
  return a && b && end - start >= 1 ? bearing(a, b) : null;
}

/** Portion du tracé entre deux distances depuis le début (ex. : la longueur d'un quai). */
export function slice(path: LatLon[], from: number, to: number, cum = cumulative(path)): LatLon[] {
  if (path.length < 2) return path;
  const a = Math.max(0, Math.min(from, to)), b = Math.min(cum.at(-1) ?? 0, Math.max(from, to));
  if (b <= a) return [];
  const first = pointAt(path, a, cum), last = pointAt(path, b, cum);
  if (!first || !last) return [];
  return [first, ...path.filter((_, i) => cum[i] > a && cum[i] < b), last];
}

/** Point à `meters` au-delà de b, dans le prolongement de a → b. */
function extrapolate(a: LatLon, b: LatLon, meters: number): LatLon {
  const d = distance(a, b);
  if (d <= 0) return b;
  const f = meters / d;
  return [b[0] + (b[0] - a[0]) * f, b[1] + (b[1] - a[1]) * f];
}

/**
 * Le quai autour d'un arrêt, le long de la voie : `length` mètres centrés sur l'arrêt. Le tracé d'une section
 * commence à son premier arrêt : on le prolonge en ligne droite pour que le quai s'étende des deux côtés.
 */
export function platform(stop: LatLon, path: LatLon[], length: number): LatLon[] {
  if (path.length < 2 || length <= 0) return [];
  const cum = cumulative(path);
  const total = cum.at(-1) ?? 0;
  if (total <= 1) return [];
  const center = project(stop, path, cum);
  const half = length / 2;
  const extended = [...path];
  let offset = 0;
  if (center - half < 0) {
    const a = pointAt(path, 0, cum), b = pointAt(path, Math.min(total, 80), cum);
    if (a && b && distance(a, b) > 1) {
      offset = half - center + 1;
      extended.unshift(extrapolate(b, a, offset));
    }
  }
  if (center + half > total) {
    const a = pointAt(path, total, cum), b = pointAt(path, Math.max(0, total - 80), cum);
    if (a && b && distance(a, b) > 1) extended.push(extrapolate(b, a, center + half - total + 1));
  }
  return slice(extended, offset + center - half, offset + center + half);
}

/** Garde au plus `max` points d'un tracé, régulièrement répartis (pour le partage). */
export function decimate(points: LatLon[], max: number): LatLon[] {
  if (points.length <= max || max < 2) return points;
  const step = (points.length - 1) / (max - 1);
  return Array.from({ length: max }, (_, i) => points[Math.round(i * step)]);
}

/** Boîte englobante [[ouest, sud], [est, nord]] pour cadrer la carte. */
export function bounds(points: LatLon[]): [[number, number], [number, number]] | null {
  if (!points.length) return null;
  let s = Infinity, w = Infinity, n = -Infinity, e = -Infinity;
  for (const [lat, lon] of points) {
    s = Math.min(s, lat); n = Math.max(n, lat); w = Math.min(w, lon); e = Math.max(e, lon);
  }
  return [[w, s], [e, n]];
}
