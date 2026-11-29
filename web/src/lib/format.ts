// Textes affichés à l'écran, en français (comme LigneFormat côté iPhone), toujours à l'heure de Paris.

const timeFormatter = new Intl.DateTimeFormat('fr-FR', { timeZone: 'Europe/Paris', hour: 'numeric', minute: '2-digit' });
const dayFormatter = new Intl.DateTimeFormat('fr-FR', { timeZone: 'Europe/Paris', weekday: 'long', day: 'numeric', month: 'long' });
const partsFormatter = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23',
});

/** « 8:38 » */
export function time(ms: number): string {
  return timeFormatter.format(ms).replace(/\s?h\s?/, ':').replace(/^(\d+):(\d)$/, '$1:0$2');
}

/** Minutes arrondies au plus proche, jamais négatives. */
export const minutes = (seconds: number) => Math.max(0, Math.round(seconds / 60));

/** « 34 min », « 1 h 05 » */
export function duration(seconds: number): string {
  const total = minutes(seconds);
  if (total < 60) return `${total} min`;
  return `${Math.floor(total / 60)} h ${String(total % 60).padStart(2, '0')}`;
}

/** Temps restant avant un départ : « à quai », « 1 min », « 12 min ». */
export function countdown(to: number, now: number): string {
  const seconds = (to - now) / 1000;
  if (seconds < 45) return 'à quai';
  return `${Math.max(1, minutes(seconds))} min`;
}

/** « 2,55 € » */
export const fare = (cents: number) => `${Math.floor(cents / 100)},${String(cents % 100).padStart(2, '0')} €`;

export const stops = (count: number) => (count <= 1 ? `${count} arrêt` : `${count} arrêts`);

export function transfers(count: number, hasTransit: boolean): string {
  if (!hasTransit) return 'Tout à pied';
  if (count === 0) return 'Direct';
  return count === 1 ? '1 correspondance' : `${count} correspondances`;
}

/** Nom d'arrêt sans la commune : « Havre-Caumartin (Paris) » → « Havre-Caumartin ». */
export function shortName(name: string | null | undefined): string {
  const text = name ?? '';
  const cut = text.lastIndexOf(' (');
  return cut >= 0 && text.endsWith(')') ? text.slice(0, cut) : text;
}

/** « 120 m », « 1,2 km » */
export function distance(meters: number): string {
  if (meters < 950) return `${Math.max(10, Math.round(meters / 10) * 10)} m`;
  return `${(meters / 1000).toFixed(1).replace('.', ',')} km`;
}

/** « aujourd'hui », « demain », « samedi 28 novembre » */
export function day(ms: number, now: number): string {
  const key = (t: number) => partsFormatter.format(t).slice(0, 10);
  if (key(ms) === key(now)) return "aujourd'hui";
  if (key(ms) === key(now + 86_400_000)) return 'demain';
  return dayFormatter.format(ms);
}

/** Valeur d'un champ <input type="datetime-local"> à l'heure de Paris, et inversement. */
export function toLocalInput(ms: number): string {
  const p = Object.fromEntries(partsFormatter.formatToParts(ms).map((x) => [x.type, x.value]));
  return `${p.year}-${p.month}-${p.day}T${p.hour}:${p.minute}`;
}

export function fromLocalInput(value: string): number | null {
  const match = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2})$/.exec(value);
  if (!match) return null;
  const naive = Date.UTC(+match[1], +match[2] - 1, +match[3], +match[4], +match[5]);
  // L'heure de Paris : on corrige deux fois pour tomber juste autour des changements d'heure.
  const offset = (t: number) => {
    const p = Object.fromEntries(partsFormatter.formatToParts(t).map((x) => [x.type, x.value]));
    return Date.UTC(+p.year, +p.month - 1, +p.day, +p.hour, +p.minute) - Math.floor(t / 60_000) * 60_000;
  };
  const first = naive - offset(naive);
  return naive - offset(first);
}

// --- Pour être dit à voix haute (annonces du guidage) ---------------------------------------------

/** « 13 h 11 », « 9 heures » */
export function spokenTime(ms: number): string {
  const [h, m] = time(ms).split(':').map(Number);
  return m === 0 ? `${h} heures` : `${h} h ${String(m).padStart(2, '0')}`;
}

/** « 1 minute », « 5 minutes », « moins d'une minute » */
export function spokenMinutes(seconds: number): string {
  const n = minutes(seconds);
  if (seconds < 45 || n < 1) return "moins d'une minute";
  return n === 1 ? '1 minute' : `${n} minutes`;
}

export const spokenStops = (n: number) => (n <= 1 ? '1 arrêt' : `${n} arrêts`);
