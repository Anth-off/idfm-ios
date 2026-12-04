// L'état de l'app web : écran affiché, recherche en cours, itinéraires trouvés, lieux enregistrés, position.
import { ApiError, DemoService, LiveService, type JourneyRequest, type Service } from './api.ts';
import { isMode } from './traffic.ts';
import type { Journey, LatLon, Mode, Place } from './types.ts';

export type Route =
  | { name: 'home' }
  | { name: 'results' }
  | { name: 'detail'; index: number }
  | { name: 'guidance' }
  | { name: 'stop'; id: string; label: string }
  | { name: 'traffic' }
  | { name: 'line'; id: string | null; code: string; mode: Mode }
  | { name: 'settings' };

export function parseRoute(path: string, search: string): Route {
  const params = new URLSearchParams(search);
  if (path === '/itineraires') return { name: 'results' };
  const detail = /^\/itineraire\/(\d+)$/.exec(path);
  if (detail) return { name: 'detail', index: Number(detail[1]) };
  if (path === '/guidage') return { name: 'guidance' };
  const stop = /^\/arret\/([A-Za-z0-9:_.-]+)$/.exec(path);
  if (stop) return { name: 'stop', id: decodeURIComponent(stop[1]), label: params.get('nom') ?? '' };
  if (path === '/trafic') return { name: 'traffic' };
  if (path === '/trafic/ligne') {
    const mode = params.get('mode');
    return { name: 'line', id: params.get('id'), code: params.get('ligne') ?? '', mode: isMode(mode) ? mode : 'other' };
  }
  if (path === '/reglages') return { name: 'settings' };
  return { name: 'home' };
}

export function routeHref(route: Route): string {
  switch (route.name) {
    case 'results': return '/itineraires';
    case 'detail': return `/itineraire/${route.index}`;
    case 'guidance': return '/guidage';
    case 'stop': return `/arret/${encodeURIComponent(route.id)}${route.label ? `?nom=${encodeURIComponent(route.label)}` : ''}`;
    case 'traffic': return '/trafic';
    case 'line': {
      const params = new URLSearchParams({ mode: route.mode, ligne: route.code });
      if (route.id) params.set('id', route.id);
      return `/trafic/ligne?${params}`;
    }
    case 'settings': return '/reglages';
    default: return '/';
  }
}

export interface UserPosition {
  point: LatLon;
  accuracy: number;
  heading: number | null;
  speed: number | null;
  at: number;
}

export interface Search {
  /** null : « Ma position ». */
  from: Place | null;
  to: Place | null;
  at: number | null;
  mode: 'departure' | 'arrival';
  wheelchair: boolean;
}

interface Saved {
  home: Place | null;
  work: Place | null;
  recents: Place[];
}

function read<T>(storage: 'local' | 'session', key: string, fallback: T): T {
  try {
    const raw = (storage === 'local' ? localStorage : sessionStorage).getItem(key);
    return raw ? (JSON.parse(raw) as T) : fallback;
  } catch {
    return fallback;
  }
}

function write(storage: 'local' | 'session', key: string, value: unknown) {
  try {
    const target = storage === 'local' ? localStorage : sessionStorage;
    if (value === null) target.removeItem(key);
    else target.setItem(key, JSON.stringify(value));
  } catch {
    // Navigation privée ou stockage plein : l'app marche sans mémoire.
  }
}

export const myPosition = (p: UserPosition): Place => ({
  id: `${p.point[1].toFixed(6)};${p.point[0].toFixed(6)}`, name: 'Ma position', label: 'Ma position', kind: 'position', lat: p.point[0], lon: p.point[1],
});

class AppState {
  route = $state<Route>(typeof location === 'undefined' ? { name: 'home' } : parseRoute(location.pathname, location.search));
  /** Le serveur a-t-il un accès PRIM ? (null : pas encore su) */
  serverLive = $state<boolean | null>(null);
  /** Démo choisie dans les réglages (pour essayer le guidage sans se déplacer). */
  demoChosen = $state(read('local', 'ligne.demo', false));
  voice = $state(read('local', 'ligne.voice', true));
  /** Prénom signé au bas des messages de partage. */
  sender = $state(read('local', 'ligne.sender', ''));

  search = $state<Search>(read('session', 'ligne.search', { from: null, to: null, at: null, mode: 'departure', wheelchair: false }));
  journeys = $state<Journey[]>(read('session', 'ligne.journeys', []));
  searchedAt = $state<number>(read('session', 'ligne.searchedAt', 0));
  loading = $state(false);
  error = $state<string | null>(null);
  selected = $state(0);

  saved = $state<Saved>(read('local', 'ligne.places', { home: null, work: null, recents: [] }));
  position = $state<UserPosition | null>(null);
  locating = $state(false);
  locationError = $state<string | null>(null);
  toast = $state<string | null>(null);

  private live = new LiveService();
  private offline = new DemoService();
  private toastTimer: ReturnType<typeof setTimeout> | null = null;

  get demo() {
    return this.demoChosen || this.serverLive === false;
  }

  get service(): Service {
    return this.demo ? this.offline : this.live;
  }

  /** Change d'écran ; l'historique du navigateur (bouton retour) suit. */
  navigate(route: Route, { replace = false } = {}) {
    const href = routeHref(route);
    const index = (history.state?.i as number | undefined) ?? 0;
    if (replace) history.replaceState({ i: index }, '', href);
    else if (`${location.pathname}${location.search}` !== href) history.pushState({ i: index + 1 }, '', href);
    this.route = route;
  }

  /** Retour à l'écran d'avant dans l'app, ou à `fallback` si on est arrivé directement ici. */
  back(fallback: Route = { name: 'home' }) {
    if (((history.state?.i as number | undefined) ?? 0) > 0) history.back();
    else this.navigate(fallback, { replace: true });
  }

  syncFromLocation() {
    this.route = parseRoute(location.pathname, location.search);
  }

  async loadConfig() {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 5000);
    try {
      const response = await fetch('/api/config', { headers: { accept: 'application/json' }, signal: controller.signal });
      const body = await response.json();
      this.serverLive = Boolean(body.live);
    } catch {
      // Serveur injoignable (hors ligne) : l'app s'ouvre quand même, en démo.
      this.serverLive = false;
    } finally {
      clearTimeout(timer);
    }
  }

  setDemo(on: boolean) {
    this.demoChosen = on;
    write('local', 'ligne.demo', on);
    this.journeys = [];
    this.persistResults();
  }

  setSender(name: string) {
    this.sender = name.slice(0, 40);
    write('local', 'ligne.sender', this.sender);
  }

  setVoice(on: boolean) {
    this.voice = on;
    write('local', 'ligne.voice', on);
  }

  showToast(text: string, duration = 3200) {
    this.toast = text;
    if (this.toastTimer) clearTimeout(this.toastTimer);
    this.toastTimer = setTimeout(() => { this.toast = null; }, duration);
  }

  // --- Lieux enregistrés ---

  remember(place: Place) {
    if (place.kind === 'position') return;
    const recents = [place, ...this.saved.recents.filter((p) => p.id !== place.id)].slice(0, 8);
    this.saved = { ...this.saved, recents };
    write('local', 'ligne.places', this.saved);
  }

  setFavorite(which: 'home' | 'work', place: Place | null) {
    this.saved = { ...this.saved, [which]: place };
    write('local', 'ligne.places', this.saved);
  }

  forget(place: Place) {
    this.saved = { ...this.saved, recents: this.saved.recents.filter((p) => p.id !== place.id) };
    write('local', 'ligne.places', this.saved);
  }

  // --- Position ---

  /** Une position pour partir d'ici (pas de suivi continu : le guidage a le sien). */
  locate(): Promise<UserPosition | null> {
    if (!('geolocation' in navigator)) {
      this.locationError = 'La localisation n\'est pas disponible sur ce navigateur.';
      return Promise.resolve(null);
    }
    if (this.position && Date.now() - this.position.at < 60_000) return Promise.resolve(this.position);
    this.locating = true;
    return new Promise((resolve) => {
      navigator.geolocation.getCurrentPosition(
        (p) => {
          this.locating = false;
          this.locationError = null;
          this.updatePosition(p);
          resolve(this.position);
        },
        (error) => {
          this.locating = false;
          this.locationError = error.code === error.PERMISSION_DENIED
            ? 'Localisation refusée : autorisez-la pour ce site dans les réglages du navigateur.'
            : 'Position introuvable pour le moment.';
          resolve(null);
        },
        { enableHighAccuracy: true, timeout: 12_000, maximumAge: 30_000 },
      );
    });
  }

  updatePosition(p: GeolocationPosition) {
    const { latitude, longitude, accuracy, heading, speed } = p.coords;
    this.position = {
      point: [latitude, longitude], accuracy,
      heading: heading === null || Number.isNaN(heading) ? null : heading,
      speed: speed === null || Number.isNaN(speed) ? null : speed,
      at: p.timestamp || Date.now(),
    };
  }

  // --- Recherche d'itinéraires ---

  async findJourneys() {
    const { to } = this.search;
    if (!to) return;
    let from = this.search.from;
    this.error = null;
    if (!from) {
      const here = this.demo ? null : await this.locate();
      if (!here && !this.demo) {
        this.error = this.locationError ?? 'Choisissez un point de départ.';
        return;
      }
      from = here ? myPosition(here) : null;
    }
    this.loading = true;
    this.journeys = [];
    this.selected = 0;
    try {
      const request: JourneyRequest = {
        from: from ?? { id: 'stop_area:IDFM:71803', name: 'Oberkampf', label: 'Oberkampf (Paris)', kind: 'stopArea', lat: 48.864228, lon: 2.369553 },
        to, at: this.search.at, mode: this.search.mode, wheelchair: this.search.wheelchair,
      };
      const found = await this.service.journeys(request);
      this.journeys = found;
      this.searchedAt = Date.now();
      if (!found.length) this.error = 'Aucun itinéraire trouvé à cette heure-là. Essayez un autre horaire ou un autre point de départ.';
    } catch (error) {
      this.error = error instanceof ApiError ? error.message : 'Recherche impossible pour le moment.';
    } finally {
      this.loading = false;
      this.persistResults();
    }
  }

  persistResults() {
    write('session', 'ligne.search', this.search);
    write('session', 'ligne.journeys', this.journeys);
    write('session', 'ligne.searchedAt', this.searchedAt);
  }

  swap() {
    const { from, to } = this.search;
    this.search = { ...this.search, from: to, to: from };
  }
}

export const app = new AppState();
