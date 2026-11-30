// Les alertes : prévenir avant de subir. Pour chaque voyageur, d'après ses trajets habituels :
// - perturbation (info trafic) ou signalement confirmé par les voyageurs, dans l'heure qui précède son départ ;
// - rappel de départ (s'il le demande) ;
// - travaux du week-end sur ses lignes, le jeudi soir ;
// - grève prévue le lendemain sur ses lignes, la veille au soir.
import { activeGroups, describe, lineKey, lineLabel } from './community.js';
import { computeHabits } from './habits.js';
import { isActive, overlaps, parisTime } from './prim.js';

const parts = new Intl.DateTimeFormat('fr-FR', {
  timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit',
  weekday: 'short', hourCycle: 'h23',
});
const WEEKDAYS = { dim: 0, lun: 1, mar: 2, mer: 3, jeu: 4, ven: 5, sam: 6 };

/** L'heure de Paris : jour de la semaine (0 = dimanche), minutes depuis minuit, date. */
export function parisNow(time) {
  const values = Object.fromEntries(parts.formatToParts(new Date(time)).map((p) => [p.type, p.value]));
  return {
    weekday: WEEKDAYS[values.weekday.replace('.', '').slice(0, 3)] ?? 0,
    minutes: Number(values.hour) * 60 + Number(values.minute),
    date: `${values.year}-${values.month}-${values.day}`,
    year: Number(values.year), month: Number(values.month), day: Number(values.day),
  };
}

/** Minuit (heure de Paris) dans `offset` jours. */
function parisMidnight(now, offset) {
  const date = new Date(Date.UTC(now.year, now.month - 1, now.day + offset));
  const text = `${date.getUTCFullYear()}${String(date.getUTCMonth() + 1).padStart(2, '0')}${String(date.getUTCDate()).padStart(2, '0')}T000000`;
  return { time: parisTime(text), date: text.slice(0, 4) + '-' + text.slice(4, 6) + '-' + text.slice(6, 8) };
}

function clock(minutes) {
  return `${Math.floor(minutes / 60)} h ${String(minutes % 60).padStart(2, '0')}`;
}

function capitalized(text) {
  return text.charAt(0).toUpperCase() + text.slice(1);
}

function shortLine(line) {
  const mode = String(line?.mode ?? '').toLowerCase();
  const prefix = { metro: 'Métro', rer: 'RER', tram: 'Tram', train: 'Ligne', bus: 'Bus', cable: 'Câble' }[mode] ?? 'Ligne';
  return `${prefix} ${line?.code ?? ''}`.trim();
}

const WORST = { blocked: 2, disrupted: 1, normal: 0 };

/**
 * Les alertes à envoyer maintenant à un voyageur (les doublons sont filtrés par leur clé).
 * @param {object} input now, habits (computeHabits), statuses (Map clé de ligne → état), groups (signalements), settings
 */
export function computeAlerts({ now, habits, statuses, groups = [], settings = {} }) {
  const options = { alerts: true, departureReminder: false, weekendWorks: true, strikes: true, ...settings };
  const here = parisNow(now);
  const alerts = [];
  const routes = (habits.routes ?? []).filter((route) => route.lines?.length);

  if (options.alerts || options.departureReminder) {
    for (const route of routes) {
      if (!route.usualDeparture) continue;
      const [hours, minutes] = route.usualDeparture.split(':').map(Number);
      const usual = hours * 60 + minutes;
      const isWeekend = here.weekday === 0 || here.weekday === 6;
      if (route.onWeekdays === isWeekend) continue;
      const until = usual - here.minutes;
      const routeKey = `${route.origin}→${route.destination}`;
      const trip = `ton trajet de ${clock(usual)} vers ${route.destination}`;

      const problems = [];
      for (const line of route.lines) {
        const status = statuses.get(lineKey(line));
        const current = (status?.disruptions ?? [])
          .filter((d) => d.level !== 'normal' && isActive(d, now))
          .sort((a, b) => WORST[b.level] - WORST[a.level])[0];
        if (current) problems.push({ line, disruption: current });
      }

      if (options.alerts && until <= 60 && until >= -5) {
        for (const { line, disruption } of problems) {
          const base = `${disruption.title ?? 'Trafic perturbé'} — ${capitalized(trip)}`;
          alerts.push({
            key: `perturbation:${here.date}:${routeKey}:${disruption.id}`,
            kind: 'disruption',
            title: `${shortLine(line)} ${disruption.level === 'blocked' ? 'interrompu' : 'perturbé'}`,
            body: `${base} : pensez à partir plus tôt ou à passer par un autre chemin.`,
            // Plan B : l'itinéraire qui évite cette ligne, calculé avant d'envoyer l'alerte (AlertEngine).
            ...(line.id ? {
              planB: {
                origin: route.origin,
                destination: route.destination,
                avoid: [line.id],
                at: Math.max(now, parisMidnight(here, 0).time + usual * 60_000),
                usualDuration: route.averageMinutes ? route.averageMinutes * 60 : null,
                base,
              },
            } : {}),
          });
        }
        const keys = new Set(route.lines.map(lineKey));
        for (const group of groups.filter((g) => g.confirmed && keys.has(g.lineKey))) {
          const minutesAgo = Math.max(0, Math.round((now - Date.parse(group.lastAt)) / 60_000));
          alerts.push({
            key: `signalement:${here.date}:${routeKey}:${group.key}:${Math.floor(Date.parse(group.firstAt) / 1_800_000)}`,
            kind: 'report',
            title: `${shortLine(group.line)} : signalé par les voyageurs`,
            body: `${describe(group)}${group.stops.length ? ` (${group.stops.join(', ')})` : ''}, il y a ${minutesAgo} min. ${capitalized(trip)}.`,
          });
        }
      }

      if (options.departureReminder && until >= 9 && until <= 16) {
        const state = problems.length
          ? problems.map(({ line, disruption }) => `${shortLine(line)} : ${disruption.title ?? 'perturbé'}`).join(' · ')
          : `${route.lines.map(shortLine).join(', ')} : trafic normal`;
        alerts.push({
          key: `depart:${here.date}:${routeKey}`,
          kind: 'departure',
          title: `Départ vers ${route.destination} dans ${until} min`,
          body: state,
        });
      }
    }
  }

  // Lignes habituelles : celles des trajets fréquents, puis les plus prises.
  const myLines = new Map();
  for (const line of [...routes.flatMap((route) => route.lines), ...(habits.lines ?? []).map((entry) => entry.line)]) {
    if (line && !myLines.has(lineKey(line))) myLines.set(lineKey(line), line);
  }
  const affecting = (from, to, test) => {
    const found = [];
    for (const [key, line] of myLines) {
      const status = statuses.get(key);
      const hit = (status?.disruptions ?? []).find((d) => d.level !== 'normal' && overlaps(d, from, to) && test(d));
      if (hit) found.push(`${shortLine(line)} : ${hit.title ?? 'perturbé'}`);
    }
    return found;
  };
  const summary = (lines) => lines.slice(0, 3).join(' · ') + (lines.length > 3 ? ` · et ${lines.length - 3} autres` : '');

  // Le jeudi soir : les travaux du week-end.
  if (options.weekendWorks && here.weekday === 4 && here.minutes >= 18 * 60 && here.minutes < 21 * 60) {
    const saturday = parisMidnight(here, 2);
    const monday = parisMidnight(here, 4);
    const works = affecting(saturday.time, monday.time, (d) => d.level === 'blocked' || /travaux/i.test(`${d.title} ${d.text}`));
    if (works.length) {
      alerts.push({ key: `travaux:${saturday.date}`, kind: 'works', title: 'Travaux ce week-end sur vos lignes', body: summary(works) });
    }
  }

  // La veille au soir : grève prévue le lendemain matin.
  if (options.strikes && here.minutes >= 19 * 60 && here.minutes < 21 * 60 + 30) {
    const tomorrow = parisMidnight(here, 1);
    const strikes = affecting(tomorrow.time + 5 * 3_600_000, tomorrow.time + 12 * 3_600_000, (d) => /gr[eè]ve|mouvement social/i.test(`${d.title} ${d.text}`));
    if (strikes.length) {
      alerts.push({ key: `greve:${tomorrow.date}`, kind: 'strike', title: 'Grève demain sur vos lignes', body: summary(strikes) });
    }
  }
  return alerts;
}

/**
 * Faut-il l'info trafic maintenant ? Seulement si un voyageur part dans l'heure, ou pour le point des
 * travaux du jeudi soir et des grèves de la veille : le quota PRIM est précieux.
 */
export function needsStatuses(profiles, now) {
  const here = parisNow(now);
  if (here.weekday === 4 && here.minutes >= 18 * 60 && here.minutes < 21 * 60) return true;
  if (here.minutes >= 19 * 60 && here.minutes < 21 * 60 + 30) return true;
  const isWeekend = here.weekday === 0 || here.weekday === 6;
  return profiles.some((profile) => profile.settings.alerts !== false || profile.settings.departureReminder
    ? (profile.habits.routes ?? []).some((route) => {
      if (!route.usualDeparture || route.onWeekdays === isWeekend) return false;
      const [hours, minutes] = route.usualDeparture.split(':').map(Number);
      const until = hours * 60 + minutes - here.minutes;
      return until <= 65 && until >= -5;
    })
    : false);
}

/** Calcule et envoie les alertes de tous les voyageurs, régulièrement. */
export class AlertEngine {
  constructor({ store, prim = null, push = null, planB = null, now = () => Date.now(), log = () => {} }) {
    this.store = store;
    this.prim = prim;
    this.push = push;
    this.planB = planB;
    this.now = now;
    this.log = log;
    this.running = false;
    this.timer = null;
    // Habitudes par compte, recalculées seulement quand ses trajets changent.
    this.habits = new Map();
  }

  habitsOf(userId, time) {
    const version = this.store.tripsVersion(userId);
    const cached = this.habits.get(userId);
    // Recalcul au moins une fois par jour (les « derniers mois » avancent).
    if (cached && cached.version === version && time - cached.at < 86_400_000) return cached.habits;
    const habits = computeHabits(this.store.items(userId, 'trip'), this.store.items(userId, 'validation'), { now: time });
    this.habits.set(userId, { version, at: time, habits });
    return habits;
  }

  start(intervalMs = 3 * 60_000) {
    this.timer = setInterval(() => this.run().catch((error) => this.log(`alertes : ${error.message}`)), intervalMs);
    this.timer.unref();
    setTimeout(() => this.run().catch((error) => this.log(`alertes : ${error.message}`)), 5_000).unref();
  }

  stop() {
    if (this.timer) clearInterval(this.timer);
  }

  /** Relance au plus vite (un signalement vient d'être confirmé). */
  kick() {
    setTimeout(() => this.run().catch((error) => this.log(`alertes : ${error.message}`)), 1_000).unref?.();
  }

  async run() {
    if (this.running) return [];
    this.running = true;
    try {
      const time = this.now();
      // Seulement les comptes servis depuis 30 jours.
      const users = this.store.usersWithTrips(time - 30 * 86_400_000);
      if (users.length === 0) return [];
      const profiles = users.map((id) => ({
        id,
        habits: this.habitsOf(id, time),
        settings: {
          alerts: this.store.setting(id, 'alerts', true),
          departureReminder: this.store.setting(id, 'departureReminder', false),
          weekendWorks: this.store.setting(id, 'weekendWorks', true),
          strikes: this.store.setting(id, 'strikes', true),
        },
      }));
      const lineIds = profiles.flatMap((p) => [
        ...p.habits.routes.flatMap((route) => route.lines ?? []),
        ...p.habits.lines.map((entry) => entry.line),
      ]).map((line) => line?.id).filter(Boolean);
      let statuses = new Map();
      if (this.prim?.configured && needsStatuses(profiles, time)) {
        try {
          statuses = await this.prim.statuses(lineIds);
        } catch (error) {
          this.log(`info trafic indisponible : ${error.message}`);
        }
      }
      const since = time - 2 * 3_600_000;
      const groups = activeGroups(this.store.reportsSince(since), this.store.votesSince(since), { now: time });
      const sent = [];
      for (const profile of profiles) {
        for (const alert of computeAlerts({ now: time, habits: profile.habits, statuses, groups, settings: profile.settings })) {
          // Plan B : seulement pour une alerte nouvelle (le Calculateur n'est pas sollicité toutes les 3 minutes).
          if (alert.planB && this.planB?.configured && !this.store.alertExists(profile.id, alert.key)) {
            const plan = await this.planB.compute(alert.planB);
            if (plan) {
              alert.body = `${alert.planB.base}. Plan B : ${plan.summary}.`;
              alert.planB.summary = plan.summary;
            }
          }
          if (alert.planB) delete alert.planB.base;
          const saved = this.store.addAlert(profile.id, alert, time);
          if (!saved) continue;
          sent.push({ userId: profile.id, ...saved });
          await this.deliver(profile.id, saved);
        }
      }
      // Ménage : signalements de plus de 6 h, alertes de plus de 7 jours.
      this.store.deleteReportsBefore(time - 6 * 3_600_000);
      this.store.deleteAlertsBefore(time - 7 * 86_400_000);
      return sent;
    } finally {
      this.running = false;
    }
  }

  async deliver(userId, alert) {
    if (!this.push?.configured) return;
    let delivered = false;
    for (const device of this.store.devices(userId)) {
      const result = await this.push.send(device, alert);
      if (result.ok) delivered = true;
      else if (result.gone) this.store.deleteDevice(device.token);
      else this.log(`notification refusée (${result.status} ${result.reason ?? ''})`);
    }
    if (delivered) this.store.markDelivered(userId, [alert.id], this.now());
  }
}

export { lineLabel };
