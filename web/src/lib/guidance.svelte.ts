// Le guidage dans le navigateur, comme GuidanceSession côté iPhone : l'étape en cours d'après l'horaire en
// temps réel et le GPS, les retards appliqués au trajet, un nouvel itinéraire si une correspondance saute
// ou si le train part sans nous, les annonces vocales, l'écran gardé allumé et le partage en direct.
import { app } from './app.svelte.ts';
import { ApiError } from './api.ts';
import * as F from './format.ts';
import * as geo from './geo.ts';
import * as live from './live.ts';
import * as tracker from './tracker.ts';
import * as V from './voice.ts';
import {
  alightingStop, boardingStop, coordinate, destination, isFrequent, lines, meaningfulLegs, origin, transitLegs,
  type Journey, type LatLon, type Leg, type Place,
} from './types.ts';

interface Clock {
  realStart: number;
  tripStart: number;
  speed: number;
}

interface Share {
  id: string;
  editKey: string;
  url: string;
}

interface Saved {
  journey: Journey;
  planned: Journey;
  demo: boolean;
  clock: Clock;
  share: Share | null;
}

export interface Notice {
  kind: 'info' | 'warning' | 'blocked' | 'live';
  text: string;
}

const STORAGE = 'ligne.trip';
const DEMO_SPEED = 8;

function save(value: Saved | null) {
  try {
    if (value) localStorage.setItem(STORAGE, JSON.stringify(value));
    else localStorage.removeItem(STORAGE);
  } catch {
    // Stockage indisponible : le trajet ne reprendra pas après rechargement.
  }
}

function load(): Saved | null {
  try {
    const raw = localStorage.getItem(STORAGE);
    return raw ? (JSON.parse(raw) as Saved) : null;
  } catch {
    return null;
  }
}

class GuidanceSession {
  active = $state(false);
  journey = $state<Journey | null>(null);
  planned = $state<Journey | null>(null);
  demo = $state(false);
  now = $state(Date.now());
  progress = $state<tracker.Progress | null>(null);
  texts = $state<tracker.TripTexts | null>(null);
  stop = $state<tracker.StopState>({ kind: 'moving' });
  boarding = $state<Record<number, live.BoardingInfo>>({});
  notice = $state<Notice | null>(null);
  gps = $state<{ point: LatLon; accuracy: number; heading: number | null; speed: number | null; at: number } | null>(null);
  gpsStatus = $state<'off' | 'searching' | 'ok' | 'weak' | 'denied'>('off');
  share = $state<Share | null>(null);
  sharing = $state(false);
  replanning = $state(false);
  alertsGranted = $state(typeof Notification !== 'undefined' && Notification.permission === 'granted');

  readonly voice = new V.Voice();
  private clock: Clock = { realStart: Date.now(), tripStart: Date.now(), speed: 1 };
  private timers: ReturnType<typeof setInterval>[] = [];
  private watchId: number | null = null;
  private wakeLock: { release(): Promise<void> } | null = null;
  private lastPhaseKey = '';
  private lastStopKey = '';
  private announcedAlighting = new Set<string>();
  private lastShared = 0;
  private lastShareKey = '';
  private lastRealtime = 0;
  private arrivedAt: number | null = null;
  private lastReplan = 0;
  private lastOnBoard = 0;

  /** Heure du trajet (accélérée en démo). */
  tripNow(real = Date.now()) {
    return this.clock.tripStart + (real - this.clock.realStart) * this.clock.speed;
  }

  get summary(): string {
    const j = this.journey;
    if (!j) return '';
    const names = lines(j).map((l) => l.name).join(' puis ');
    return `${names || 'À pied'} · arrivée ${F.time(j.arrival)}`;
  }

  /** Retard (ms) de l'arrivée sur l'itinéraire choisi au départ. */
  get delay(): number {
    return this.journey && this.planned ? this.journey.arrival - this.planned.arrival : 0;
  }

  get boardingInfo(): live.BoardingInfo | null {
    const p = this.progress;
    const j = this.journey;
    if (!p || !j || !p.nextTransitLeg) return null;
    const index = j.legs.indexOf(p.nextTransitLeg);
    return this.boarding[index] ?? live.boardingInfo(p.nextTransitLeg);
  }

  // --- Début, reprise, fin ------------------------------------------------------------------------

  start(journey: Journey, { demo = false }: { demo?: boolean } = {}) {
    this.teardown();
    this.journey = journey;
    this.planned = journey;
    this.demo = demo;
    this.clock = { realStart: Date.now(), tripStart: Date.now(), speed: demo ? DEMO_SPEED : 1 };
    this.share = null;
    this.boarding = {};
    this.notice = demo ? { kind: 'info', text: `Démo : le trajet avance ${DEMO_SPEED} fois plus vite.` } : null;
    this.lastPhaseKey = '';
    this.lastStopKey = '';
    this.announcedAlighting = new Set();
    this.arrivedAt = null;
    this.voice.enabled = app.voice;
    this.voice.unlock();
    this.voice.say(V.start(journey));
    this.begin();
    this.persist();
  }

  /** Après un rechargement de la page : le trajet reprend où il en était. */
  resume() {
    const saved = load();
    if (!saved) return false;
    const trip = (saved.clock.tripStart + (Date.now() - saved.clock.realStart) * saved.clock.speed);
    // Trajet fini depuis plus de 10 minutes : on n'y revient pas.
    if (trip > saved.journey.arrival + 10 * 60_000) {
      save(null);
      return false;
    }
    this.journey = saved.journey;
    this.planned = saved.planned;
    this.demo = saved.demo;
    this.clock = saved.clock;
    this.share = saved.share;
    this.voice.enabled = app.voice;
    this.begin();
    return true;
  }

  private begin() {
    this.active = true;
    this.tick();
    this.timers.push(setInterval(() => this.tick(), 1000));
    if (!this.demo) {
      this.startGps();
      this.timers.push(setInterval(() => this.refreshRealtime(), 15_000));
      this.refreshRealtime(true);
    }
    this.requestWakeLock();
    document.addEventListener('visibilitychange', this.onVisibility);
  }

  private onVisibility = () => {
    if (document.visibilityState === 'visible' && this.active) {
      this.requestWakeLock();
      this.tick();
      this.refreshRealtime(true);
    }
  };

  async stopGuidance() {
    const share = this.share;
    if (share && this.journey && !this.demo) {
      // La page du proche affiche « trajet arrêté », puis le lien expire tout seul.
      await app.service.updateShare(share.id, share.editKey, this.snapshot('stopped', false)).catch(() => undefined);
    }
    this.teardown();
    this.active = false;
    this.journey = null;
    this.planned = null;
    this.progress = null;
    this.texts = null;
    this.share = null;
    this.notice = null;
    save(null);
  }

  private teardown() {
    for (const t of this.timers) clearInterval(t);
    this.timers = [];
    if (this.watchId !== null) navigator.geolocation?.clearWatch(this.watchId);
    this.watchId = null;
    this.gpsStatus = 'off';
    this.wakeLock?.release().catch(() => undefined);
    this.wakeLock = null;
    this.voice.stop();
    document.removeEventListener('visibilitychange', this.onVisibility);
  }

  private persist() {
    if (!this.journey || !this.planned) return;
    save({ journey: $state.snapshot(this.journey), planned: $state.snapshot(this.planned), demo: this.demo, clock: this.clock, share: this.share ? { ...this.share } : null });
  }

  private async requestWakeLock() {
    try {
      const nav = navigator as Navigator & { wakeLock?: { request(type: 'screen'): Promise<{ release(): Promise<void> }> } };
      if (nav.wakeLock && document.visibilityState === 'visible') this.wakeLock = await nav.wakeLock.request('screen');
    } catch {
      // Écran gardé allumé refusé (batterie faible) : le guidage continue.
    }
  }

  setVoice(on: boolean) {
    app.setVoice(on);
    this.voice.enabled = on;
    if (on) {
      this.voice.unlock();
      const p = this.progress;
      if (p && this.journey) this.voice.say(V.step(p, this.journey, this.boardingInfo, this.now) ?? 'Annonces vocales activées.');
    } else {
      this.voice.stop();
    }
  }

  async enableAlerts() {
    if (typeof Notification === 'undefined') {
      app.showToast('Les alertes ne sont pas disponibles sur ce navigateur. Sur iPhone, ajoutez d\'abord le site à l\'écran d\'accueil.');
      return;
    }
    const result = await Notification.requestPermission();
    this.alertsGranted = result === 'granted';
    if (!this.alertsGranted) app.showToast('Alertes refusées : autorisez-les dans les réglages du navigateur.');
  }

  private alert(title: string, body: string) {
    if (!this.alertsGranted || document.visibilityState === 'visible') return;
    navigator.serviceWorker?.ready
      .then((registration) => registration.showNotification(title, { body, icon: '/icons/icon-192.png', tag: 'guidage', badge: '/icons/favicon-32.png' }))
      .catch(() => {
        try { new Notification(title, { body, icon: '/icons/icon-192.png', tag: 'guidage' }); } catch { /* rien */ }
      });
  }

  // --- GPS ---------------------------------------------------------------------------------------

  private startGps() {
    if (!('geolocation' in navigator)) return;
    this.gpsStatus = 'searching';
    this.watchId = navigator.geolocation.watchPosition(
      (p) => {
        app.updatePosition(p);
        const pos = app.position;
        if (!pos) return;
        this.gps = pos;
        this.gpsStatus = pos.accuracy <= 65 ? 'ok' : 'weak';
        this.onGps();
      },
      (error) => {
        this.gpsStatus = error.code === error.PERMISSION_DENIED ? 'denied' : 'weak';
      },
      { enableHighAccuracy: true, maximumAge: 0, timeout: 30_000 },
    );
  }

  /** Le GPS dit-il quelque chose de neuf : déjà dans un train, train parti sans nous ? */
  private onGps() {
    const j = this.journey;
    const p = this.progress;
    const gps = this.gps;
    if (!j || !p || !gps || this.demo) return;
    const now = this.tripNow();
    // Dans un train (plus tôt ou plus tard que prévu) : le trajet se recale sur ce train.
    if ((p.phase === 'walking' || p.phase === 'waiting' || p.phase === 'transfer' || p.phase === 'notStarted') && now - this.lastOnBoard > 30_000) {
      const from = p.legIndex ?? 0;
      const found = live.detectOnBoard(j, gps.point, gps.heading, gps.speed, now, from);
      if (found && Math.abs(found.delta) > 30_000) {
        this.lastOnBoard = now;
        this.journey = live.boarding(j, found.legIndex, found.delta);
        const line = j.legs[found.legIndex].line;
        this.notice = { kind: 'live', text: `Vous êtes dans ${line?.name ?? 'la rame'} : horaires recalés sur ce train.` };
        this.persist();
        this.tick();
      }
    }
  }

  // --- À chaque seconde --------------------------------------------------------------------------

  tick() {
    const j = this.journey;
    if (!j) return;
    const now = this.tripNow();
    this.now = now;
    const gps = !this.demo && this.gps && Date.now() - this.gps.at < 20_000 ? this.gps : null;
    const p = tracker.progress(j, now, gps?.point ?? null, gps?.accuracy ?? null);
    this.progress = p;
    this.texts = tracker.texts(p, j, now);
    const state = tracker.stopState(p, now, gps?.point ?? null, gps?.speed ?? null);
    this.stop = state;
    this.announce(p, state, j, now);

    if (p.phase === 'arrived') {
      if (this.arrivedAt === null) {
        this.arrivedAt = Date.now();
        this.pushShare(true);
      }
      return;
    }

    // Correspondance devenue impossible (retard) : nouvel itinéraire.
    const broken = live.firstBrokenConnection(j, now);
    if (broken !== null && !this.replanning && Date.now() - this.lastReplan > 60_000) {
      const leg = j.legs[broken];
      this.notice = { kind: 'warning', text: `Correspondance avec ${leg.line?.name ?? 'la ligne suivante'} manquée : recherche d'un nouvel itinéraire…` };
      this.replan('correspondance');
    }

    // Train parti sans nous (GPS : toujours sur le quai, ou loin de la ligne).
    const next = p.nextTransitLeg;
    if (gps && next && p.phase !== 'riding' && !this.replanning && Date.now() - this.lastReplan > 60_000
      && live.missedDeparture(next, now, gps.point, gps.speed)) {
      this.notice = { kind: 'warning', text: `${next.line?.name ?? 'Le train'} est parti : recherche d'un nouvel itinéraire…` };
      this.replan('raté');
    }

    this.pushShare(false);
  }

  private announce(p: tracker.Progress, state: tracker.StopState, j: Journey, now: number) {
    const phaseKey = `${p.phase}-${p.legIndex}`;
    if (phaseKey !== this.lastPhaseKey) {
      const first = this.lastPhaseKey === '';
      this.lastPhaseKey = phaseKey;
      if (!first) {
        const text = V.step(p, j, this.boardingInfo, now);
        this.voice.say(text);
        if (p.phase === 'arrived') this.alert('Vous êtes arrivé', V.arrived(j));
      }
    }
    const stopKey = tracker.stopStateKey(state);
    if (stopKey !== this.lastStopKey) {
      this.lastStopKey = stopKey;
      const leg = p.leg;
      if (leg && state.kind === 'docked') {
        const alight = alightingStop(leg);
        const index = leg.stops.findIndex((s) => s.id === state.stop.id);
        const remaining = leg.stops.length - 1 - index;
        if (index > 0) this.voice.say(V.docked(state.stop, remaining, state.stop.id === alight?.id));
      }
      if (leg && state.kind === 'departing') {
        const alight = alightingStop(leg);
        const index = leg.stops.findIndex((s) => s.id === state.stop.id);
        if (alight && index === leg.stops.length - 2 && !this.announcedAlighting.has(`${leg.id}-${alight.id}`)) {
          this.announcedAlighting.add(`${leg.id}-${alight.id}`);
          this.voice.say(V.nextIsAlighting(alight));
          this.alert(`Prochain arrêt : ${F.shortName(alight.name)}`, 'Préparez-vous à descendre.');
        }
      }
    }
  }

  // --- Temps réel ---------------------------------------------------------------------------------

  async refreshRealtime(force = false) {
    const j = this.journey;
    const p = this.progress;
    if (!j || !p || this.demo || !app.service.live) return;
    if (!force && Date.now() - this.lastRealtime < 55_000) return;
    if (document.visibilityState !== 'visible' && Date.now() - this.lastRealtime < 120_000) return;
    this.lastRealtime = Date.now();
    const now = this.tripNow();
    try {
      if (p.phase === 'riding' && p.leg && p.legIndex !== null) {
        await this.refreshRide(j, p.leg, p.legIndex, now);
      } else if (p.nextTransitLeg) {
        await this.refreshBoarding(j, p.nextTransitLeg, now);
      }
    } catch (error) {
      if (error instanceof ApiError && (error.code === 'budget' || error.code === 'quota')) {
        this.notice = { kind: 'info', text: 'Temps réel en pause (limite de requêtes atteinte) : horaires prévus.' };
      }
    }
  }

  /** Avant de monter : notre train (ou la rame qu'on attrapera, au métro), sa voie et son retard. */
  private async refreshBoarding(j: Journey, leg: Leg, now: number) {
    const stop = boardingStop(leg);
    const index = j.legs.indexOf(leg);
    if (!stop || !leg.line?.id || index < 0) return;
    const passages = await app.service.departures(stop.id, leg.line.id, 8);
    if (this.journey !== j) return;
    this.boarding = { ...this.boarding, [index]: live.boardingInfo(leg, passages) ?? this.boarding[index] };
    let updated = j;
    if (isFrequent(leg.line.mode)) {
      // Métro, tram : on prendra la première rame qui part une fois sur le quai.
      const train = live.catchableTrain(leg.departure, live.readyTime(j, index, now), leg.line, passages);
      if (train && Math.abs(train.time - leg.departure) >= 30_000) updated = live.boardingRetimed(j, index, train.time);
    } else {
      const d = live.delta(leg, 0, false, passages);
      if (d !== null && Math.abs(d) >= 30_000) updated = live.delayed(j, d, index);
    }
    this.applyUpdate(j, updated);
  }

  /** Dans la rame : l'heure d'arrivée de notre rame à l'arrêt de descente. */
  private async refreshRide(j: Journey, leg: Leg, index: number, now: number) {
    const last = leg.stops.length - 1;
    const stop = alightingStop(leg);
    if (!stop || !leg.line?.id || last < 1 || stop.arrival - now < 30_000) return;
    const passages = await app.service.arrivals(stop.id, leg.line.id, 8);
    if (this.journey !== j) return;
    const d = live.delta(leg, last, true, passages);
    if (d !== null && Math.abs(d) >= 30_000) this.applyUpdate(j, live.delayed(j, d, index, last));
    // La correspondance suivante : sa voie, pour l'annoncer à l'avance.
    const nextIndex = j.legs.findIndex((l, i) => i > index && l.kind === 'transit');
    const next = j.legs[nextIndex];
    if (next?.line?.id && (next.line.mode === 'rer' || next.line.mode === 'train') && !this.boarding[nextIndex]?.platform) {
      const s = boardingStop(next);
      if (s) {
        const departures = await app.service.departures(s.id, next.line.id, 8).catch(() => []);
        const info = live.boardingInfo(next, departures);
        if (info && this.journey === j) this.boarding = { ...this.boarding, [nextIndex]: info };
      }
    }
  }

  private applyUpdate(before: Journey, after: Journey) {
    if (after === before || this.journey !== before) return;
    const change = after.arrival - before.arrival;
    this.journey = after;
    if (Math.abs(change) >= 90_000) {
      this.voice.say(V.arrivalChanged(after, change));
      this.notice = {
        kind: change > 0 ? 'warning' : 'live',
        text: change > 0 ? `Retard de ${F.minutes(change / 1000)} min : arrivée prévue à ${F.time(after.arrival)}.` : `${F.minutes(-change / 1000)} min d'avance : arrivée prévue à ${F.time(after.arrival)}.`,
      };
    }
    this.persist();
    this.tick();
  }

  // --- Nouvel itinéraire ---------------------------------------------------------------------------

  /** `why` : correspondance manquée, train raté, ou demande du voyageur. */
  async replan(why: 'correspondance' | 'raté' | 'demande' = 'demande') {
    const j = this.journey;
    const p = this.progress;
    const dest = j ? destination(j) : null;
    if (!j || !p || !dest || this.replanning) return;
    this.replanning = true;
    this.lastReplan = Date.now();
    if (why === 'demande') this.notice = { kind: 'info', text: 'Recherche d\'un nouvel itinéraire…' };
    const now = this.tripNow();
    try {
      let from: Place | null = null;
      let ride: { leg: Leg; stop: number } | null = null;
      if (p.phase === 'riding' && p.leg && p.nextStop) {
        // Dans la rame : on repart du prochain arrêt, la suite du trajet en rame est gardée.
        const k = p.leg.stops.findIndex((s) => s.id === p.nextStop?.id);
        if (k > 0) {
          ride = { leg: p.leg, stop: k };
          from = live.replanStart(p.leg.stops[k]);
        }
      }
      if (!from) {
        const here = this.gps && Date.now() - this.gps.at < 60_000 ? this.gps.point : (p.position ?? null);
        from = here
          ? { id: `${here[1].toFixed(6)};${here[0].toFixed(6)}`, name: 'Ma position', label: 'Ma position', kind: 'position', lat: here[0], lon: here[1] }
          : origin(j);
      }
      if (!from) return;
      const at = ride ? ride.leg.stops[ride.stop].arrival : now;
      const options = await app.service.journeys({ from, to: dest, at: this.demo ? null : at, mode: 'departure', wheelchair: app.search.wheelchair });
      if (this.journey !== j) return;
      let next = ride ? live.bestContinuation(options, ride.leg, ride.stop) : options.reduce<Journey | null>((best, o) => (!best || o.arrival < best.arrival ? o : best), null);
      if (!next) {
        this.notice = { kind: 'blocked', text: 'Pas d\'autre itinéraire trouvé pour le moment. Réessayez dans un instant.' };
        return;
      }
      if (ride) next = live.splicing(ride.leg, ride.stop, next);
      if (live.isSameRoute(next, j)) {
        this.notice = null;
        this.journey = next;
      } else {
        this.journey = next;
        this.boarding = {};
        const first = transitLegs(next).find((l) => l.departure >= now);
        const text = first?.line
          ? `Nouvel itinéraire : ${first.line.name} à ${F.time(first.departure)}, arrivée ${F.time(next.arrival)}.`
          : `Nouvel itinéraire : arrivée ${F.time(next.arrival)}.`;
        this.notice = { kind: 'live', text };
        this.voice.say(text, { interrupt: true });
        this.alert('Nouvel itinéraire', text);
      }
      this.lastPhaseKey = '';
      this.persist();
      this.pushShare(true, true);
      this.tick();
    } catch (error) {
      this.notice = { kind: 'warning', text: error instanceof ApiError ? error.message : 'Recalcul impossible pour le moment.' };
    } finally {
      this.replanning = false;
    }
  }

  // --- Boutons de secours ---------------------------------------------------------------------------

  /** « Je suis dans le RER B » : la rame est partie maintenant avec nous. */
  boardNow() {
    const j = this.journey;
    const p = this.progress;
    const leg = p?.nextTransitLeg;
    if (!j || !leg) return;
    const index = j.legs.indexOf(leg);
    this.journey = live.boarding(j, index, this.tripNow() - leg.departure);
    this.notice = { kind: 'live', text: `C'est noté : vous êtes dans ${leg.line?.name ?? 'la rame'}.` };
    this.persist();
    this.tick();
  }

  /** « Je suis descendu » : la section en rame se termine maintenant. */
  alightNow() {
    const j = this.journey;
    const p = this.progress;
    if (!j || !p?.leg || p.phase !== 'riding' || p.legIndex === null) return;
    const leg = p.leg;
    const last = leg.stops.length - 1;
    const now = this.tripNow();
    this.journey = live.delayed(j, now - leg.arrival, p.legIndex, Math.max(0, last));
    this.notice = { kind: 'live', text: 'C\'est noté : vous êtes descendu.' };
    this.persist();
    this.tick();
  }

  // --- Partage en direct ---------------------------------------------------------------------------

  snapshot(status: 'active' | 'arrived' | 'stopped', includeLegs: boolean) {
    const j = this.journey as Journey;
    const p = this.progress ?? tracker.progress(j, this.tripNow());
    const now = this.tripNow();
    const t = tracker.texts(p, j, now);
    const iso = (ms: number) => new Date(ms).toISOString();
    const lineInfo = (l: NonNullable<Leg['line']>) => ({ code: l.code, name: l.name, color: l.color, textColor: l.textColor, round: l.mode === 'metro' });
    const round = (x: number) => Math.round(x * 100_000) / 100_000;
    return {
      status,
      sender: app.sender || null,
      origin: F.shortName(origin(j)?.name) || null,
      destination: F.shortName(destination(j)?.name) || 'Destination',
      departure: iso(j.departure),
      arrival: iso(j.arrival),
      arrivalText: F.time(j.arrival),
      delayMinutes: Math.round(this.delay / 60_000),
      phase: t.phase,
      caption: t.caption,
      headline: t.headline,
      bigValue: t.bigValue,
      bigUnit: t.bigUnit,
      next: t.next,
      line: t.line ? lineInfo(t.line) : null,
      progress: p.journeyFraction,
      position: p.position ? { lat: round(p.position[0]), lon: round(p.position[1]), estimated: p.positionIsEstimated } : null,
      notice: this.notice?.text ?? null,
      demo: this.demo,
      legs: includeLegs
        ? meaningfulLegs(j).map((leg) => ({
          kind: leg.kind,
          line: leg.line ? lineInfo(leg.line) : null,
          from: F.shortName(boardingStop(leg)?.name ?? leg.from?.name) || null,
          to: F.shortName(alightingStop(leg)?.name ?? leg.to?.name) || null,
          departure: iso(leg.departure),
          arrival: iso(leg.arrival),
          path: geo.decimate(leg.path, 80).map(([lat, lon]) => [round(lat), round(lon)]),
        }))
        : undefined,
    };
  }

  async startShare() {
    if (!this.journey || this.sharing) return null;
    if (this.share) return this.share;
    this.sharing = true;
    try {
      const created = await app.service.createShare(this.snapshot('active', true));
      this.share = created;
      this.lastShared = Date.now();
      this.persist();
      return created;
    } catch (error) {
      app.showToast(error instanceof ApiError ? error.message : 'Partage impossible pour le moment.');
      return null;
    } finally {
      this.sharing = false;
    }
  }

  async stopShare() {
    const share = this.share;
    this.share = null;
    this.persist();
    if (share) await app.service.stopShare(share.id, share.editKey);
  }

  private pushShare(force: boolean, includeLegs = false) {
    const share = this.share;
    const p = this.progress;
    if (!share || !p || !this.journey) return;
    const key = `${p.phase}-${p.legIndex}-${p.stopsRemaining}-${F.minutes(p.remaining)}`;
    // Toutes les 20 s au plus, ou à chaque étape.
    if (!force && key === this.lastShareKey && Date.now() - this.lastShared < 20_000) return;
    if (!force && Date.now() - this.lastShared < 5_000) return;
    this.lastShareKey = key;
    this.lastShared = Date.now();
    const status = p.phase === 'arrived' ? 'arrived' : 'active';
    app.service.updateShare(share.id, share.editKey, this.snapshot(status, includeLegs)).catch(() => undefined);
  }

  shareMessage(url: string): string {
    const j = this.journey;
    if (!j) return url;
    const dest = F.shortName(destination(j)?.name) || 'ma destination';
    const names = lines(j).map((l) => l.name);
    let text = `Je suis en route vers ${dest}`;
    if (names.length) text += ` (${names.join(' puis ')})`;
    text += `. Arrivée prévue à ${F.time(j.arrival)}. Suis mon trajet en direct : ${url}`;
    if (app.sender.trim()) text += ` — ${app.sender.trim()}`;
    return text;
  }

  /** Position estimée à cet instant précis (pour animer la rame à chaque image). */
  liveProgress(): tracker.Progress | null {
    const j = this.journey;
    if (!j) return null;
    const gps = !this.demo && this.gps && Date.now() - this.gps.at < 20_000 ? this.gps : null;
    return tracker.progress(j, this.tripNow(), gps?.point ?? null, gps?.accuracy ?? null);
  }

  /** Le point de la carte où l'on est : GPS s'il est bon, sinon la position estimée. */
  userPoint(): LatLon | null {
    if (!this.demo && this.gps && Date.now() - this.gps.at < 30_000) return this.gps.point;
    return this.progress?.position ?? null;
  }

  isOnTrack(leg: Leg | null): boolean {
    const gps = this.gps;
    if (!leg || !gps) return false;
    return geo.distanceToPath(gps.point, tracker.trackOf(leg)) < 120;
  }

  coordinateOf(place: Place | null) {
    return coordinate(place);
  }
}

export const guidance = new GuidanceSession();
