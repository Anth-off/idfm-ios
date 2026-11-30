// La carte (une seule pour toute l'app) : itinéraires aux couleurs des lignes, arrêts, point bleu du GPS,
// rame qui avance pendant le guidage. Les écrans la pilotent par ce contrôleur.
import type { GeoJSONSource, LngLatLike, Map as MapLibre, Marker } from 'maplibre-gl';
import * as geo from '../lib/geo.ts';
import { platformLength, coordinate, boardingStop, alightingStop, type Journey, type LatLon, type Leg, type Line, type Place } from '../lib/types.ts';

type Feature = GeoJSON.Feature<GeoJSON.Geometry, Record<string, unknown>>;
const collection = (features: Feature[]): GeoJSON.FeatureCollection<GeoJSON.Geometry, Record<string, unknown>> => ({ type: 'FeatureCollection', features });
const lngLat = (p: LatLon): [number, number] => [p[1], p[0]];
const lineString = (path: LatLon[], properties: Record<string, unknown>): Feature => ({
  type: 'Feature', properties, geometry: { type: 'LineString', coordinates: path.map(lngLat) },
});
const point = (p: LatLon, properties: Record<string, unknown>): Feature => ({ type: 'Feature', properties, geometry: { type: 'Point', coordinates: lngLat(p) } });

export const PARIS: LatLon = [48.8566, 2.3522];
const WALK = '#8A93A3';

export interface Padding {
  top: number;
  bottom: number;
  left: number;
  right: number;
}

function circlePolygon(center: LatLon, meters: number): Feature {
  const points: [number, number][] = [];
  const dLat = meters / 110_540;
  const dLon = meters / (111_320 * Math.cos((center[0] * Math.PI) / 180));
  for (let i = 0; i <= 48; i++) {
    const a = (i / 48) * Math.PI * 2;
    points.push([center[1] + dLon * Math.cos(a), center[0] + dLat * Math.sin(a)]);
  }
  return { type: 'Feature', properties: {}, geometry: { type: 'Polygon', coordinates: [points] } };
}

export class MapController {
  map: MapLibre | null = null;
  private ready: Promise<void>;
  private resolveReady: () => void = () => {};
  private userMarker: Marker | null = null;
  private userElement: HTMLElement | null = null;
  private vehicleMarker: Marker | null = null;
  private vehicleElement: HTMLElement | null = null;
  private vehicleKey = '';
  private placeMarker: Marker | null = null;
  /** La caméra suit-elle le voyageur (ou la rame) ? Un geste sur la carte l'arrête. */
  following: 'user' | 'vehicle' | null = null;
  onFollowChange: (following: boolean) => void = () => {};
  private lastFollow = 0;
  private lastPosition: LatLon | null = null;

  constructor() {
    this.ready = new Promise((resolve) => { this.resolveReady = resolve; });
  }

  // Le moteur de carte est chargé à part (gros fichier) : ses marqueurs arrivent avec la carte.
  private MarkerClass: typeof Marker | null = null;
  private padding: Padding = { top: 0, bottom: 0, left: 0, right: 0 };

  attach(map: MapLibre, MarkerClass: typeof Marker) {
    this.map = map;
    this.MarkerClass = MarkerClass;
    map.setPadding(this.padding);
    map.on('load', () => {
      map.addSource('accuracy', { type: 'geojson', data: collection([]) });
      map.addSource('route', { type: 'geojson', data: collection([]), lineMetrics: false });
      map.addSource('platform', { type: 'geojson', data: collection([]) });
      map.addSource('stops', { type: 'geojson', data: collection([]) });
      map.addLayer({ id: 'accuracy', type: 'fill', source: 'accuracy', paint: { 'fill-color': '#2F6BFF', 'fill-opacity': 0.12 } });
      map.addLayer({ id: 'accuracy-edge', type: 'line', source: 'accuracy', paint: { 'line-color': '#2F6BFF', 'line-opacity': 0.35, 'line-width': 1 } });
      map.addLayer({
        id: 'route-casing', type: 'line', source: 'route', filter: ['==', ['get', 'kind'], 'transit'],
        layout: { 'line-cap': 'round', 'line-join': 'round' },
        paint: { 'line-color': '#0E1116', 'line-opacity': ['get', 'opacity'], 'line-width': ['interpolate', ['linear'], ['zoom'], 10, ['*', 1.6, ['get', 'width']], 16, ['*', 2.6, ['get', 'width']]] },
      });
      map.addLayer({
        id: 'route-glow', type: 'line', source: 'route', filter: ['all', ['==', ['get', 'kind'], 'transit'], ['==', ['get', 'selected'], true]],
        layout: { 'line-cap': 'round', 'line-join': 'round' },
        paint: { 'line-color': ['get', 'color'], 'line-opacity': ['*', 0.28, ['get', 'opacity']], 'line-blur': 6, 'line-width': ['interpolate', ['linear'], ['zoom'], 10, ['*', 2.4, ['get', 'width']], 16, ['*', 3.6, ['get', 'width']]] },
      });
      map.addLayer({
        id: 'route-walk', type: 'line', source: 'route', filter: ['==', ['get', 'kind'], 'walk'],
        layout: { 'line-cap': 'round', 'line-join': 'round' },
        paint: { 'line-color': WALK, 'line-opacity': ['get', 'opacity'], 'line-width': ['interpolate', ['linear'], ['zoom'], 10, 2.5, 16, 4.5], 'line-dasharray': [0.2, 1.8] },
      });
      map.addLayer({
        id: 'route-line', type: 'line', source: 'route', filter: ['==', ['get', 'kind'], 'transit'],
        layout: { 'line-cap': 'round', 'line-join': 'round' },
        paint: { 'line-color': ['get', 'color'], 'line-opacity': ['get', 'opacity'], 'line-width': ['interpolate', ['linear'], ['zoom'], 10, ['get', 'width'], 16, ['*', 1.9, ['get', 'width']]] },
      });
      map.addLayer({
        id: 'platform', type: 'line', source: 'platform', layout: { 'line-cap': 'butt' },
        paint: { 'line-color': '#F2F4F7', 'line-opacity': 0.9, 'line-width': ['interpolate', ['linear'], ['zoom'], 14, 6, 19, 26] },
      });
      map.addLayer({
        id: 'stops', type: 'circle', source: 'stops',
        paint: {
          'circle-radius': ['interpolate', ['linear'], ['zoom'], 10, ['case', ['get', 'major'], 4.5, 2], 16, ['case', ['get', 'major'], 8, 4.5]],
          'circle-color': ['case', ['get', 'major'], '#F2F4F7', '#0E1116'],
          'circle-stroke-color': ['case', ['get', 'major'], '#0E1116', ['get', 'color']],
          'circle-stroke-width': ['case', ['get', 'major'], 3, 1.6],
          'circle-opacity': ['get', 'opacity'],
          'circle-stroke-opacity': ['get', 'opacity'],
        },
      });
      map.addLayer({
        id: 'stop-labels', type: 'symbol', source: 'stops', minzoom: 12, filter: ['get', 'major'],
        layout: {
          'text-field': ['get', 'name'], 'text-font': ['Noto Sans Bold'], 'text-size': 12, 'text-offset': [0, 1.3], 'text-anchor': 'top',
          'text-max-width': 9, 'text-optional': true,
        },
        paint: { 'text-color': '#F2F4F7', 'text-halo-color': '#0E1116', 'text-halo-width': 1.6, 'text-opacity': ['get', 'opacity'] },
      });
      this.resolveReady();
    });
    // Un geste de l'utilisateur sur la carte arrête le suivi automatique.
    const stopFollowing = (event: { originalEvent?: unknown }) => {
      if (event.originalEvent && this.following) {
        this.following = null;
        this.onFollowChange(false);
      }
    };
    map.on('dragstart', stopFollowing);
    map.on('zoomstart', stopFollowing);
    map.on('rotatestart', stopFollowing);
  }

  async whenReady() {
    await this.ready;
    return this.map as MapLibre;
  }

  setPadding(padding: Padding) {
    this.padding = padding;
    this.map?.setPadding(padding);
  }

  private async setData(source: string, features: Feature[]) {
    const map = await this.whenReady();
    (map.getSource(source) as GeoJSONSource | undefined)?.setData(collection(features));
  }

  /** Itinéraires proposés : celui choisi en avant, les autres estompés. */
  async showJourneys(journeys: Journey[], selected: number, { fit = true } = {}) {
    const features: Feature[] = [];
    const stops: Feature[] = [];
    journeys.forEach((journey, index) => {
      const isSelected = index === selected;
      if (!isSelected) features.push(...this.legFeatures(journey.legs, false));
    });
    const chosen = journeys[selected];
    if (chosen) {
      features.push(...this.legFeatures(chosen.legs, true));
      stops.push(...this.stopFeatures(chosen.legs, 1));
    }
    await this.setData('route', features);
    await this.setData('stops', stops);
    await this.setData('platform', []);
    if (fit && chosen) this.fitJourney(chosen);
  }

  /** Le trajet du guidage : la partie déjà faite s'estompe. */
  async showGuidance(journey: Journey, legIndex: number | null, along: LatLon | null) {
    const features: Feature[] = [];
    journey.legs.forEach((leg, index) => {
      const done = legIndex !== null && index < legIndex;
      if (legIndex !== null && index === legIndex && along && leg.path.length >= 2) {
        const cum = geo.cumulative(leg.path);
        const at = geo.project(along, leg.path, cum);
        const total = cum.at(-1) ?? 0;
        const passed = geo.slice(leg.path, 0, at, cum);
        const ahead = geo.slice(leg.path, at, total, cum);
        features.push(...this.legFeatures([{ ...leg, path: passed }], true, 0.35));
        features.push(...this.legFeatures([{ ...leg, path: ahead }], true, 1));
      } else {
        features.push(...this.legFeatures([leg], true, done ? 0.35 : 1));
      }
    });
    await this.setData('route', features);
    await this.setData('stops', this.stopFeatures(journey.legs, 1, legIndex));
  }

  private legFeatures(legs: Leg[], selected: boolean, opacity = selected ? 1 : 0.32): Feature[] {
    return legs
      .filter((leg) => (leg.kind === 'transit' || leg.kind === 'walk' || leg.kind === 'transfer') && leg.path.length >= 2)
      .map((leg) => lineString(leg.path, {
        kind: leg.kind === 'transit' ? 'transit' : 'walk',
        color: leg.line ? `#${leg.line.color}` : WALK,
        opacity,
        selected,
        width: selected ? (leg.line?.mode === 'bus' ? 4 : 5) : 3,
      }));
  }

  private stopFeatures(legs: Leg[], opacity: number, currentLeg: number | null = null): Feature[] {
    const features: Feature[] = [];
    legs.forEach((leg, index) => {
      if (leg.kind !== 'transit') return;
      const dim = currentLeg !== null && index < currentLeg ? 0.35 : opacity;
      leg.stops.forEach((stop, k) => {
        const c = coordinate(stop);
        if (!c) return;
        const major = k === 0 || k === leg.stops.length - 1;
        features.push(point(c, { name: stop.name, color: leg.line ? `#${leg.line.color}` : WALK, major, opacity: dim }));
      });
    });
    return features;
  }

  fitJourney(journey: Journey, animate = true) {
    const points = journey.legs.flatMap((l) => (l.path.length ? l.path : l.stops.map(coordinate).filter((c): c is LatLon => Boolean(c))));
    this.fitPoints(points, animate);
  }

  fitPoints(points: LatLon[], animate = true, maxZoom = 16) {
    const box = geo.bounds(points);
    if (!box || !this.map) return;
    this.following = null;
    this.onFollowChange(false);
    this.map.fitBounds(box, { padding: 48, maxZoom, duration: animate ? 900 : 0, essential: true });
  }

  flyTo(p: LatLon, zoom = 15, animate = true) {
    this.map?.flyTo({ center: lngLat(p) as LngLatLike, zoom, duration: animate ? 1100 : 0, essential: true, curve: 1.3 });
  }

  /** Un lieu choisi (arrêt, adresse) : un repère sur la carte. */
  async showPlace(place: Place | null) {
    await this.whenReady();
    this.placeMarker?.remove();
    this.placeMarker = null;
    const c = coordinate(place);
    if (!c || !this.map) return;
    const el = document.createElement('div');
    el.className = 'map-place';
    el.innerHTML = '<span></span>';
    this.placeMarker = new (this.MarkerClass as typeof Marker)({ element: el, anchor: 'bottom' }).setLngLat(lngLat(c)).addTo(this.map);
  }

  async clearRoute() {
    await this.setData('route', []);
    await this.setData('stops', []);
    await this.setData('platform', []);
  }

  /** Le quai à rejoindre, dessiné le long de la voie à la longueur des rames. */
  async showPlatform(leg: Leg | null) {
    const stop = leg ? boardingStop(leg) : null;
    const c = coordinate(stop);
    if (!leg || !c || leg.path.length < 2) {
      await this.setData('platform', []);
      return;
    }
    const length = platformLength(leg.line?.mode ?? 'other');
    const platform = geo.platform(c, leg.path, length);
    await this.setData('platform', platform.length >= 2 ? [lineString(platform, {})] : []);
  }

  // --- Le voyageur et la rame ---------------------------------------------------------------------

  async setUser(position: LatLon | null, accuracy: number | null = null, heading: number | null = null) {
    const map = await this.whenReady();
    if (!position) {
      this.userMarker?.remove();
      this.userMarker = null;
      await this.setData('accuracy', []);
      return;
    }
    if (!this.userMarker) {
      const el = document.createElement('div');
      el.className = 'map-user';
      el.innerHTML = '<span class="halo"></span><span class="cone"></span><span class="dot"></span>';
      this.userElement = el;
      this.userMarker = new (this.MarkerClass as typeof Marker)({ element: el, rotationAlignment: 'map', pitchAlignment: 'map' }).setLngLat(lngLat(position)).addTo(map);
    } else {
      this.userMarker.setLngLat(lngLat(position));
    }
    if (this.userElement) {
      this.userElement.classList.toggle('has-heading', heading !== null);
      if (heading !== null) this.userElement.style.setProperty('--heading', `${heading}deg`);
    }
    await this.setData('accuracy', accuracy && accuracy > 8 && accuracy < 2000 ? [circlePolygon(position, accuracy)] : []);
    if (this.following === 'user') this.followTo(position);
  }

  /** La rame (ou le bus) sur la ligne, orientée dans le sens de la marche. */
  async setVehicle(position: LatLon | null, line: Line | null, bearing: number | null, state: 'moving' | 'docked' = 'moving') {
    const map = await this.whenReady();
    if (!position || !line) {
      this.vehicleMarker?.remove();
      this.vehicleMarker = null;
      this.vehicleKey = '';
      return;
    }
    const key = `${line.code}-${line.color}-${line.mode}`;
    if (!this.vehicleMarker || key !== this.vehicleKey) {
      this.vehicleMarker?.remove();
      const el = document.createElement('div');
      el.className = `map-vehicle mode-${line.mode}`;
      el.style.setProperty('--line', `#${line.color}`);
      el.style.setProperty('--line-text', `#${line.textColor}`);
      const label = line.mode === 'tram' && !line.code.toUpperCase().startsWith('T') ? `T${line.code}` : line.code;
      el.innerHTML = `<span class="arrow"></span><span class="badge">${label.replace(/[<>&"]/g, '')}</span>`;
      this.vehicleElement = el;
      this.vehicleKey = key;
      this.vehicleMarker = new (this.MarkerClass as typeof Marker)({ element: el }).setLngLat(lngLat(position)).addTo(map);
    } else {
      this.vehicleMarker.setLngLat(lngLat(position));
    }
    if (this.vehicleElement) {
      this.vehicleElement.classList.toggle('docked', state === 'docked');
      if (bearing !== null) {
        const mapBearing = map.getBearing();
        this.vehicleElement.style.setProperty('--bearing', `${bearing - mapBearing}deg`);
      }
    }
    if (this.following === 'vehicle') this.followTo(position);
  }

  follow(target: 'user' | 'vehicle' | null, position: LatLon | null = null, zoom = 16) {
    this.following = target;
    this.onFollowChange(Boolean(target));
    if (target && position && this.map) {
      this.lastFollow = performance.now();
      this.map.easeTo({ center: lngLat(position), zoom: Math.max(this.map.getZoom(), zoom), duration: 800, essential: true });
    }
  }

  private followTo(position: LatLon) {
    if (!this.map) return;
    const nowMs = performance.now();
    // Pas plus d'un déplacement de caméra par seconde : la rame glisse, la carte suit en douceur.
    if (nowMs - this.lastFollow < 1000 && this.lastPosition && geo.distance(position, this.lastPosition) < 30) return;
    this.lastFollow = nowMs;
    this.lastPosition = position;
    this.map.easeTo({ center: lngLat(position), duration: 1000, easing: (t) => t, essential: true });
  }

  /** Les marqueurs de bout de trajet (départ, arrivée) pour un itinéraire. */
  endpoints(journey: Journey | null): LatLon[] {
    if (!journey) return [];
    const first = journey.legs[0];
    const last = journey.legs.at(-1);
    const start = coordinate(first?.from) ?? first?.path[0] ?? (first ? coordinate(boardingStop(first)) : null);
    const end = coordinate(last?.to) ?? last?.path.at(-1) ?? (last ? coordinate(alightingStop(last)) : null);
    return [start, end].filter((c): c is LatLon => Boolean(c));
  }
}

export const mapController = new MapController();
