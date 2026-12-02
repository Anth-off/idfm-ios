// Statistiques d'utilisation anonymes de l'app (version App Store) et leur résumé pour le tableau de bord de la
// version TestFlight.
//
// Ce qui arrive : un numéro tiré au hasard à l'installation de l'app (renouvelé par l'app tous les 13 mois, jamais
// relié à un compte), la version de l'app, sa langue, et des événements : première ouverture (« install »), session
// (sa durée), écran consulté, fonction utilisée (« action »). Ni position, ni recherche, ni adresse IP (la route
// n'est pas journalisée). Conformément à la « mesure d'audience » de la CNIL : statistiques anonymes pour l'éditeur
// seul, jamais partagées, gardées 13 mois, refus possible dans l'app (tout est alors effacé).

const DAY = 86_400_000;
export const STATS_KINDS = new Set(['install', 'session', 'screen', 'action']);
export const STATS_RETENTION = 395 * DAY;
const INSTALL = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const NAME = /^[a-z0-9_]{1,32}$/;

const parisFormat = new Intl.DateTimeFormat('fr-CA', { timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit' });
/** « 2026-12-03 » : le jour à Paris. */
export function parisDay(ms) {
  return parisFormat.format(new Date(ms));
}

export function cleanInstall(value) {
  const install = typeof value === 'string' ? value.trim().toLowerCase() : '';
  return INSTALL.test(install) ? install : null;
}

/** Un lot d'événements envoyé par l'app, vérifié ; null s'il est illisible. Les événements trop vieux (plus de
 * 30 jours), dans le futur ou mal formés sont écartés un à un. */
export function cleanStats(body, now) {
  const install = cleanInstall(body?.install);
  const channel = body?.channel === 'testflight' ? 'testflight' : (body?.channel === 'appstore' ? 'appstore' : null);
  if (!install || !channel || !Array.isArray(body.events) || body.events.length > 200) return null;
  const version = typeof body.version === 'string' && /^[0-9][0-9A-Za-z .()-]{0,19}$/.test(body.version) ? body.version : null;
  const lang = typeof body.lang === 'string' && /^[a-z]{2}$/.test(body.lang) ? body.lang : null;
  const events = [];
  for (const event of body.events) {
    const kind = event?.kind;
    const at = Number(event?.at);
    if (!STATS_KINDS.has(kind) || !Number.isFinite(at) || at < now - 30 * DAY || at > now + 10 * 60_000) continue;
    const name = kind === 'screen' || kind === 'action' ? (NAME.test(event.name ?? '') ? event.name : null) : null;
    if ((kind === 'screen' || kind === 'action') && !name) continue;
    const duration = kind === 'session' ? Math.round(Number(event.duration)) : null;
    if (kind === 'session' && !(duration >= 1 && duration <= 86_400)) continue;
    events.push({ kind, name, at: Math.round(at), day: parisDay(at), duration });
  }
  return { install, channel, version, lang, events };
}

function median(values) {
  if (!values.length) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const middle = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[middle] : Math.round((sorted[middle - 1] + sorted[middle]) / 2);
}

const ratio = (part, whole) => (whole ? Math.round((part / whole) * 1000) / 1000 : null);
const shift = (day, days) => parisDay(Date.parse(`${day}T12:00:00Z`) + days * DAY);

/** Le résumé du tableau de bord, pour un canal (« appstore » : les vrais utilisateurs ; « testflight » : les tests).
 * Que des nombres : jamais le numéro d'une installation. */
export function summarizeStats(store, { now, channel = 'appstore' }) {
  const today = parisDay(now);
  const since30 = shift(today, -29), since7 = shift(today, -6);
  const one = (sql, ...args) => store.sql(sql).get(...args);
  const all = (sql, ...args) => store.sql(sql).all(...args);

  const perDay = new Map(all(`
    SELECT day,
           SUM(kind = 'install') AS installs,
           COUNT(DISTINCT install) AS active,
           SUM(kind = 'session') AS sessions,
           AVG(CASE WHEN kind = 'session' THEN duration END) AS avg
      FROM stats_events WHERE channel = ? AND day >= ? GROUP BY day`, channel, since30).map((r) => [r.day, r]));
  const days = [];
  for (let i = 29; i >= 0; i--) {
    const day = shift(today, -i);
    const r = perDay.get(day);
    days.push({ day, installs: Number(r?.installs ?? 0), active: Number(r?.active ?? 0), sessions: Number(r?.sessions ?? 0),
                avgSeconds: r?.avg == null ? null : Math.round(r.avg) });
  }

  const active = (since) => Number(one('SELECT COUNT(DISTINCT install) AS n FROM stats_events WHERE channel = ? AND day >= ?', channel, since).n);
  const durations = all(`SELECT duration FROM stats_events WHERE channel = ? AND kind = 'session' AND day >= ?`, channel, since7)
    .map((r) => Number(r.duration));
  const active7 = active(since7);

  // Reviennent-ils ? Chaque installation des 30 derniers jours (avant aujourd'hui) : revenue un autre jour, le
  // lendemain (J+1), et 7 jours ou plus après (J+7, pour celles d'il y a au moins 7 jours).
  const seen = new Map();
  for (const r of all('SELECT DISTINCT install, day FROM stats_events WHERE channel = ? AND day >= ?', channel, shift(today, -60))) {
    if (!seen.has(r.install)) seen.set(r.install, new Set());
    seen.get(r.install).add(r.day);
  }
  let cohort = 0, returned = 0, day1Cohort = 0, day1 = 0, day7Cohort = 0, day7 = 0;
  for (const r of all(`SELECT install, MIN(day) AS d0 FROM stats_events WHERE channel = ? AND kind = 'install' AND day >= ? AND day < ?
                       GROUP BY install`, channel, since30, today)) {
    const daysSeen = [...(seen.get(r.install) ?? [])];
    cohort += 1;
    if (daysSeen.some((d) => d > r.d0)) returned += 1;
    day1Cohort += 1;
    if (daysSeen.includes(shift(r.d0, 1))) day1 += 1;
    if (r.d0 <= shift(today, -7)) {
      day7Cohort += 1;
      if (daysSeen.some((d) => d >= shift(r.d0, 7))) day7 += 1;
    }
  }

  const top = (kind) => all(`SELECT name, COUNT(*) AS n, COUNT(DISTINCT install) AS users FROM stats_events
                              WHERE channel = ? AND kind = ? AND day >= ? GROUP BY name ORDER BY n DESC LIMIT 20`, channel, kind, since7)
    .map((r) => ({ name: r.name, count: Number(r.n), users: Number(r.users) }));
  const split = (column, since) => all(`SELECT ${column} AS value, COUNT(DISTINCT install) AS users FROM stats_events
                                        WHERE channel = ? AND day >= ? GROUP BY ${column} ORDER BY users DESC LIMIT 10`, channel, since)
    .map((r) => ({ value: r.value ?? '?', users: Number(r.users) }));

  return {
    channel,
    generatedAt: now,
    today,
    totals: {
      installs: Number(one(`SELECT COUNT(*) AS n FROM stats_events WHERE channel = ? AND kind = 'install'`, channel).n),
      installsToday: days[days.length - 1].installs,
      installs7: days.slice(-7).reduce((sum, d) => sum + d.installs, 0),
      active1: active(today),
      active7,
      active30: active(since30),
    },
    sessions7: {
      count: durations.length,
      avgSeconds: durations.length ? Math.round(durations.reduce((a, b) => a + b, 0) / durations.length) : null,
      medianSeconds: median(durations),
      perUser: active7 ? Math.round((durations.length / active7) * 10) / 10 : null,
    },
    retention: { cohort, returned: ratio(returned, cohort), day1: ratio(day1, day1Cohort), day1Cohort,
                 day7: ratio(day7, day7Cohort), day7Cohort },
    days,
    screens: top('screen'),
    actions: top('action'),
    versions: split('version', since7),
    languages: split('lang', since30),
  };
}

/** Les comptes (« Se connecter avec Apple ») : combien, et créés quand. Que des nombres. */
export function accountStats(store, now) {
  const today = parisDay(now);
  const created = store.sql('SELECT created_at FROM users').all().map((r) => parisDay(Number(r.created_at)));
  const perDay = new Map();
  for (const day of created) perDay.set(day, (perDay.get(day) ?? 0) + 1);
  const days = [];
  for (let i = 29; i >= 0; i--) {
    const day = shift(today, -i);
    days.push({ day, created: perDay.get(day) ?? 0 });
  }
  return { total: created.length, new7: days.slice(-7).reduce((sum, d) => sum + d.created, 0), days };
}
