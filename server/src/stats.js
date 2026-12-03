// Chiffres du serveur, sans rien de personnel (ni adresse, ni nom, ni identifiant) : comptes créés par jour (heure de
// Paris), comptes utilisés récemment, appareils avec notifications, données synchronisées, signalements, trajets
// partagés en cours. Lecture seule. Sur le serveur, sans même que ce fichier y soit déployé :
//   docker compose exec -T api node --disable-warning=ExperimentalWarning --input-type=module - < src/stats.js
import { DatabaseSync } from 'node:sqlite';

const db = new DatabaseSync(process.env.DATABASE_PATH || './data/mon-reseau-idf.db', { readOnly: true });
const now = Date.now();
const DAY = 86_400_000;
const jour = new Intl.DateTimeFormat('fr-CA', { timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit' });
const rows = (sql, ...args) => db.prepare(sql).all(...args);
const count = (sql, ...args) => Number(db.prepare(sql).get(...args).n);
const table = name => count("SELECT COUNT(*) AS n FROM sqlite_master WHERE type = 'table' AND name = ?", name) > 0;

const lines = [];
const comptes = rows('SELECT created_at FROM users').map(r => Number(r.created_at));
lines.push(`Comptes : ${comptes.length} au total`);
const parJour = new Map();
comptes.filter(t => t >= now - 14 * DAY).forEach(t => {
  const d = jour.format(new Date(t));
  parJour.set(d, (parJour.get(d) || 0) + 1);
});
lines.push(`Comptes créés ces 14 derniers jours : ${[...parJour].sort().map(([d, n]) => `${d} : ${n}`).join(', ') || 'aucun'}`);
lines.push(`Comptes créés ces dernières 24 h : ${comptes.filter(t => t >= now - DAY).length}`);
lines.push(`Comptes utilisés ces 7 derniers jours : ${count('SELECT COUNT(DISTINCT user_id) AS n FROM sessions WHERE last_used_at >= ?', now - 7 * DAY)}`);
lines.push(`Comptes utilisés ces dernières 24 h : ${count('SELECT COUNT(DISTINCT user_id) AS n FROM sessions WHERE last_used_at >= ?', now - DAY)}`);
lines.push(`Appareils avec notifications : ${count('SELECT COUNT(*) AS n FROM devices')}`);
const sortes = rows('SELECT kind, COUNT(*) AS n FROM items WHERE deleted = 0 GROUP BY kind ORDER BY kind')
  .map(r => `${{ place: 'lieux', favorite: 'favoris', trip: 'trajets', validation: 'validations Navigo', setting: 'réglages' }[r.kind] || r.kind} ${r.n}`);
lines.push(`Données synchronisées : ${sortes.join(', ') || 'aucune'}`);
if (table('reports')) {
  lines.push(`Signalements de voyageurs : ${count('SELECT COUNT(*) AS n FROM reports')} au total, ` +
             `${count('SELECT COUNT(*) AS n FROM reports WHERE created_at >= ?', now - 7 * DAY)} ces 7 derniers jours`);
}
if (table('kv')) {
  lines.push(`Trajets partagés en cours : ${count('SELECT COUNT(*) AS n FROM kv WHERE expires_at IS NULL OR expires_at > ?', now)}`);
}
if (table('stats_events')) {
  // Statistiques d'utilisation anonymes (version App Store, à partir de la 1.1) : des nombres seulement.
  for (const channel of ['appstore', 'testflight']) {
    const label = channel === 'appstore' ? 'App Store' : 'TestFlight';
    const installs = rows("SELECT at FROM stats_events WHERE channel = ? AND kind = 'install'", channel).map(r => Number(r.at));
    const parJourInstall = new Map();
    installs.filter(t => t >= now - 7 * DAY).forEach(t => {
      const d = jour.format(new Date(t));
      parJourInstall.set(d, (parJourInstall.get(d) || 0) + 1);
    });
    const actifs = since => count('SELECT COUNT(DISTINCT install) AS n FROM stats_events WHERE channel = ? AND at >= ?', channel, since);
    const sessions = rows("SELECT duration FROM stats_events WHERE channel = ? AND kind = 'session' AND at >= ?", channel, now - DAY)
      .map(r => Number(r.duration));
    const moyenne = sessions.length ? Math.round(sessions.reduce((a, b) => a + b, 0) / sessions.length) : 0;
    lines.push(`Statistiques ${label} : ${installs.length} nouveaux en tout (${[...parJourInstall].sort().map(([d, n]) => `${d} : ${n}`).join(', ') || 'aucun ces 7 jours'}), ` +
               `${actifs(now - DAY)} actifs ces 24 h, ${actifs(now - 7 * DAY)} ces 7 jours, ${sessions.length} ouvertures ces 24 h` +
               (sessions.length ? ` (durée moyenne ${Math.floor(moyenne / 60)} min ${moyenne % 60} s)` : ''));
  }
}
console.log(lines.map(l => `- ${l}`).join('\n'));
