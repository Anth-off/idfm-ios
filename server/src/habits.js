// Les habitudes, déduites des trajets synchronisés : trajets fréquents (et l'heure habituelle de départ),
// lignes les plus prises, stations de validation, et le bilan des derniers mois.

const TIME_ZONE = 'Europe/Paris';

const parts = new Intl.DateTimeFormat('fr-FR', {
  timeZone: TIME_ZONE, year: 'numeric', month: '2-digit', day: '2-digit',
  hour: '2-digit', minute: '2-digit', weekday: 'short', hourCycle: 'h23',
});

function local(date) {
  const values = Object.fromEntries(parts.formatToParts(date).map((p) => [p.type, p.value]));
  return {
    month: `${values.year}-${values.month}`,
    minutes: Number(values.hour) * 60 + Number(values.minute),
    weekend: values.weekday.startsWith('sam') || values.weekday.startsWith('dim'),
  };
}

function hhmm(minutes) {
  const m = Math.round(minutes) % 1440;
  return `${String(Math.floor(m / 60)).padStart(2, '0')}:${String(m % 60).padStart(2, '0')}`;
}

function median(values) {
  if (values.length === 0) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const middle = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2;
}

function normalized(name) {
  return String(name ?? '').trim().toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '');
}

function parseTrip(item) {
  try {
    const trip = JSON.parse(item.data);
    const start = Date.parse(trip.start);
    const end = Date.parse(trip.end);
    if (!Number.isFinite(start)) return null;
    return {
      start,
      end: Number.isFinite(end) ? end : start,
      origin: String(trip.origin ?? ''),
      destination: String(trip.destination ?? ''),
      lines: Array.isArray(trip.lines) ? trip.lines.filter((l) => l && typeof l.code === 'string') : [],
    };
  } catch {
    return null;
  }
}

function parseValidation(item) {
  try {
    const validation = JSON.parse(item.data);
    return typeof validation.station === 'string' && validation.station ? validation.station : null;
  } catch {
    return null;
  }
}

/**
 * @param {{data: string}[]} tripItems éléments « trip »
 * @param {{data: string}[]} validationItems éléments « validation »
 */
export function computeHabits(tripItems, validationItems = [], { now = Date.now(), months = 6 } = {}) {
  const trips = tripItems.map(parseTrip).filter(Boolean).sort((a, b) => a.start - b.start);

  // Trajets fréquents : même départ et même arrivée (un trajet incomplet, sans arrivée, ne compte pas).
  const routes = new Map();
  for (const trip of trips) {
    if (!trip.origin || !trip.destination) continue;
    const key = `${normalized(trip.origin)}→${normalized(trip.destination)}`;
    const route = routes.get(key) ?? { origin: trip.origin, destination: trip.destination, count: 0, lastAt: 0, weekday: [], weekend: [], durations: [], lineSets: new Map() };
    const when = local(new Date(trip.start));
    route.count += 1;
    route.origin = trip.origin;
    route.destination = trip.destination;
    route.lastAt = Math.max(route.lastAt, trip.start);
    (when.weekend ? route.weekend : route.weekday).push(when.minutes);
    if (trip.end > trip.start) route.durations.push((trip.end - trip.start) / 60000);
    // Les lignes prises le plus souvent pour ce trajet.
    if (trip.lines.length) {
      const signature = trip.lines.map((line) => `${line.mode ?? ''}:${line.code}`).join('>');
      const set = route.lineSets.get(signature) ?? { lines: trip.lines, count: 0 };
      set.count += 1;
      set.lines = trip.lines;
      route.lineSets.set(signature, set);
    }
    routes.set(key, route);
  }
  const topRoutes = [...routes.values()]
    .filter((route) => route.count >= 2)
    .sort((a, b) => b.count - a.count || b.lastAt - a.lastAt)
    .slice(0, 5)
    .map((route) => {
      const usual = route.weekday.length >= route.weekend.length ? route.weekday : route.weekend;
      return {
        origin: route.origin,
        destination: route.destination,
        count: route.count,
        lastAt: new Date(route.lastAt).toISOString(),
        usualDeparture: usual.length >= 2 ? hhmm(median(usual)) : null,
        onWeekdays: route.weekday.length >= route.weekend.length,
        averageMinutes: route.durations.length ? Math.round(route.durations.reduce((a, b) => a + b, 0) / route.durations.length) : null,
        lines: [...route.lineSets.values()].sort((a, b) => b.count - a.count)[0]?.lines ?? [],
      };
    });

  // Lignes les plus prises.
  const lines = new Map();
  for (const trip of trips) {
    for (const line of trip.lines) {
      const key = `${line.mode ?? ''}:${line.code}`;
      const entry = lines.get(key) ?? { line, count: 0 };
      entry.count += 1;
      entry.line = line;
      lines.set(key, entry);
    }
  }
  const topLines = [...lines.values()].sort((a, b) => b.count - a.count).slice(0, 8);

  // Stations où l'on valide le plus.
  const stations = new Map();
  for (const name of validationItems.map(parseValidation).filter(Boolean)) {
    stations.set(name, (stations.get(name) ?? 0) + 1);
  }
  const topStations = [...stations.entries()].sort((a, b) => b[1] - a[1]).slice(0, 5).map(([name, count]) => ({ name, count }));

  // Les derniers mois.
  const byMonth = new Map();
  for (const trip of trips) {
    const month = local(new Date(trip.start)).month;
    const entry = byMonth.get(month) ?? { month, trips: 0, minutes: 0 };
    entry.trips += 1;
    entry.minutes += Math.max(0, Math.round((trip.end - trip.start) / 60000));
    byMonth.set(month, entry);
  }
  const recentMonths = [];
  const cursor = new Date(now);
  for (let i = 0; i < months; i += 1) {
    const month = local(cursor).month;
    recentMonths.unshift(byMonth.get(month) ?? { month, trips: 0, minutes: 0 });
    cursor.setUTCDate(1);
    cursor.setUTCMonth(cursor.getUTCMonth() - 1);
  }

  return {
    tripCount: trips.length,
    validationCount: validationItems.length,
    routes: topRoutes,
    lines: topLines,
    stations: topStations,
    months: recentMonths,
  };
}
