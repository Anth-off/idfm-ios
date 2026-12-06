// Un véhicule suivi sur l'écran verrouillé et dans la Dynamic Island (Live Activity) : l'app donne le jeton de sa Live
// Activity et le véhicule ; le serveur pousse ensuite d'où il vient, son prochain arrêt, l'heure d'arrivée et son retard
// dès qu'ils changent, puis ferme la Live Activity au terminus. Sans compte ; rien n'est écrit sur disque : un jeton
// n'est gardé que le temps du suivi (3 heures au plus). Après un redémarrage du serveur, l'app redonne son jeton.

/**
 * Un arrêt est derrière le véhicule une fois quitté : à son départ quand il y reste à quai (son arrivée est connue à
 * part), sinon 30 s après son heure de passage (comme dans l'app).
 */
const BEHIND = 30;
const isBehind = (call, nowSec) => call.at <= (Number.isFinite(call.arr) ? nowSec : nowSec - BEHIND);

/**
 * Ce qu'affiche la Live Activity, d'après le détail du véhicule (`vehicleDetail`) : les mêmes règles que la fiche de
 * l'app (LiveVehicleProgress). Les heures sont en secondes depuis 1970.
 */
export function activityState(detail, nowSec) {
  const calls = (detail?.calls ?? []).filter((call) => call && typeof call.name === 'string' && Number.isFinite(call.at));
  const ahead = calls.filter((call) => !isBehind(call, nowSec));
  const passed = calls.filter((call) => isBehind(call, nowSec)).at(-1) ?? null;
  const prev = detail?.prev && typeof detail.prev.name === 'string' && Number.isFinite(detail.prev.at) ? detail.prev : null;
  let previous = passed && passed.at >= (prev?.at ?? -Infinity) ? passed : prev;
  const next = ahead[0] ?? null;
  if (previous && next && previous.name === next.name) previous = null;
  // À quai au prochain arrêt (arrivé, pas encore reparti ; au terminus d'où il part, en attendant son départ).
  const docked = Boolean(next && Number.isFinite(next.arr) && next.arr <= nowSec);
  return {
    previous: previous?.name ?? null,
    previousAt: previous?.at ?? null,
    next: next?.name ?? null,
    // L'arrivée à quai quand le véhicule y reste (RER, trains), sinon l'heure de passage.
    nextAt: next ? (Number.isFinite(next.arr) ? next.arr : next.at) : null,
    // À quai : l'heure de son départ.
    departAt: docked ? next.at : null,
    later: ahead.slice(1, 3).map((call) => call.name),
    delay: Number.isFinite(detail?.delay) ? Math.round(detail.delay) : null,
    done: !next,
  };
}

/** Ce qui mérite une notification : un autre arrêt, une minute de retard en plus ou en moins, une arrivée décalée. */
function stateKey(state) {
  return JSON.stringify([
    state.previous, state.next, state.later, state.done,
    state.delay === null ? null : Math.round(state.delay / 60),
    state.nextAt === null ? null : Math.round(state.nextAt / 45),
    state.departAt === null || state.departAt === undefined ? null : Math.round(state.departAt / 45),
  ]);
}

export class Follows {
  constructor({
    vehicles, push, now = () => Date.now(), log = () => {},
    interval = 15_000, maxFollows = 5000, maxDuration = 3 * 3600_000, lostAfter = 5 * 60_000, refreshAfter = 10 * 60_000,
  }) {
    this.vehicles = vehicles;
    this.push = push;
    this.now = now;
    this.log = log;
    this.interval = interval;
    this.maxFollows = maxFollows;
    this.maxDuration = maxDuration;
    this.lostAfter = lostAfter;
    this.refreshAfter = refreshAfter;
    this.follows = new Map();
    this.sent = 0;
    this.failed = 0;
    this.timer = null;
    this.running = false;
  }

  get configured() {
    return Boolean(this.push?.configured && this.vehicles);
  }

  get size() {
    return this.follows.size;
  }

  start() {
    if (this.timer) return;
    this.timer = setInterval(() => {
      this.tick().catch((error) => this.log(`suivi écran verrouillé : ${error.message}`));
    }, this.interval);
    this.timer.unref?.();
  }

  stop() {
    clearInterval(this.timer);
    this.timer = null;
  }

  /** Suit ce véhicule pour ce jeton (un jeton suit un seul véhicule) ; null si le véhicule est inconnu. */
  add({ token, vehicle, environment = 'production' }) {
    const detail = this.vehicles?.detail(vehicle);
    if (!detail) return null;
    const nowMs = this.now();
    const state = activityState(detail, Math.round(nowMs / 1000));
    this.follows.delete(token);
    this.follows.set(token, {
      token,
      vehicle,
      environment: environment === 'sandbox' ? 'sandbox' : 'production',
      until: nowMs + this.maxDuration,
      // L'app affiche déjà cet état : rien à envoyer tant qu'il ne change pas.
      state,
      key: stateKey(state),
      sentAt: nowMs,
      lostSince: null,
    });
    // Au-delà du plafond, les plus anciens suivis s'arrêtent (sans notification : leur Live Activity vieillit seule).
    while (this.follows.size > this.maxFollows) this.follows.delete(this.follows.keys().next().value);
    return { until: Math.round((nowMs + this.maxDuration) / 1000), state };
  }

  remove(token) {
    return this.follows.delete(token);
  }

  /** Toutes les 15 s : les suivis dont l'affichage a changé reçoivent une notification. */
  async tick() {
    if (this.running) return;
    this.running = true;
    try {
      const nowMs = this.now();
      const nowSec = Math.round(nowMs / 1000);
      const jobs = [];
      for (const follow of [...this.follows.values()]) {
        const detail = this.vehicles?.detail(follow.vehicle);
        if (!detail) {
          // Disparu de la carte (fin de course entre deux réponses de PRIM, ou perdu de vue) : fermé au bout de 5 min.
          follow.lostSince ??= nowMs;
          if (nowMs - follow.lostSince >= this.lostAfter) jobs.push(this.end(follow, { ...follow.state, done: true }, nowSec));
          continue;
        }
        follow.lostSince = null;
        const state = activityState(detail, nowSec);
        if (state.done || nowMs >= follow.until) {
          jobs.push(this.end(follow, { ...state, done: true }, nowSec));
          continue;
        }
        const key = stateKey(state);
        if (key === follow.key && nowMs - follow.sentAt < this.refreshAfter) continue;
        // Un nouvel arrêt : tout de suite (priorité haute) ; un retard ou une heure qui bouge : sans urgence.
        const priority = state.next !== follow.state.next ? 10 : 5;
        follow.state = state;
        follow.key = key;
        follow.sentAt = nowMs;
        jobs.push(this.update(follow, state, priority, nowSec));
      }
      await Promise.all(jobs);
    } finally {
      this.running = false;
    }
  }

  async update(follow, state, priority, nowSec) {
    const result = await this.push.sendActivity(follow, {
      event: 'update',
      state,
      priority,
      // Sans nouvelle dans 10 minutes (serveur arrêté), l'app montre que l'affichage n'est plus à jour.
      staleDate: nowSec + 600,
    });
    this.count(result);
    if (result.gone) this.follows.delete(follow.token);
    return result;
  }

  async end(follow, state, nowSec) {
    this.follows.delete(follow.token);
    const result = await this.push.sendActivity(follow, { event: 'end', state, priority: 10, dismissalDate: nowSec + 120 });
    this.count(result);
    return result;
  }

  count(result) {
    if (result?.ok) this.sent += 1;
    else this.failed += 1;
  }

  /** Pour le journal horaire : suivis en cours et notifications de la dernière heure. */
  drainStats() {
    const stats = { follows: this.follows.size, sent: this.sent, failed: this.failed };
    this.sent = 0;
    this.failed = 0;
    return stats;
  }
}
