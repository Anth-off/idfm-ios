// Point d'entrée : lit la configuration (variables d'environnement), ouvre la base et sert l'API.
import { createHash } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { dirname, join } from 'node:path';
import { AlertEngine } from './alerts.js';
import { APNs } from './apns.js';
import { AppleAuth } from './apple.js';
import { createApp } from './app.js';
import { openStore } from './db.js';
import { Follows } from './follow.js';
import { Prim } from './prim.js';
import { createRelay } from './relay.js';
import { loadLineColors } from './opendata.js';
import { InfoTrafic } from './trafic.js';
import { PlanB } from './planb.js';
import { HASH_INSTALLATION, Pont, stockagePont } from './pont.js';
import { startVehicleService } from './vehicles-service.js';
import { Voices } from './voix.js';
import { Weather } from './weather.js';
import { STATS_RETENTION } from './usage.js';

function env(name, fallback = null) {
  const value = process.env[name];
  return value === undefined || value === '' ? fallback : value;
}

const privateKeyFile = env('APPLE_PRIVATE_KEY_FILE');
const privateKey = env('APPLE_PRIVATE_KEY') ?? (privateKeyFile ? readFileSync(privateKeyFile, 'utf8') : null);
const clientIds = env('APPLE_CLIENT_IDS', 'com.anthoff.ligne').split(',').map((id) => id.trim()).filter(Boolean);

const databasePath = env('DATABASE_PATH', './data/mon-reseau-idf.db');
const store = openStore(databasePath);
const apple = new AppleAuth({ clientIds, teamId: env('APPLE_TEAM_ID'), keyId: env('APPLE_KEY_ID'), privateKey });
const log = (line) => console.log(`${new Date().toISOString()} ${line}`);

// Relais PRIM : l'app passe par ici pour les données d'Île-de-France Mobilités (clé PRIM côté serveur).
const relay = env('PRIM_API_KEY') ? createRelay({ store, primKey: env('PRIM_API_KEY'), appToken: env('APP_TOKEN') }) : null;

// Alertes : info trafic lue à travers le relais (même cache que l'app), notifications Apple (la même clé
// .p8, si elle a aussi le service APNs).
const prim = new Prim({
  apiKey: env('PRIM_API_KEY'),
  ...(relay ? {
    baseURL: 'http://relais.local/',
    headers: { 'x-ligne-token': env('APP_TOKEN') ?? '' },
    fetch: (url, init) => relay.handle(new Request(url, { headers: init?.headers })),
  } : {}),
});
// Les notifications (alertes, Live Activity du véhicule suivi) : la clé APNs (.p8) de l'équipe, sinon celle de
// « Sign in with Apple » si elle a aussi le service APNs.
const pushKeyFile = env('APPLE_PUSH_KEY_FILE');
const pushKey = env('APPLE_PUSH_KEY') ?? (pushKeyFile ? readFileSync(pushKeyFile, 'utf8') : null);
const push = new APNs({
  teamId: env('APPLE_TEAM_ID'),
  keyId: pushKey ? env('APPLE_PUSH_KEY_ID') : (env('APPLE_PUSH_KEY_ID') ?? env('APPLE_KEY_ID')),
  privateKey: pushKey ?? privateKey,
  topic: clientIds[0],
});
// Info trafic de toutes les lignes, bus compris (PRIM « Info trafic », une requête toutes les 2 minutes) : pour l'onglet
// Trafic de l'app, et pour les alertes des lignes de bus (sans requête ligne par ligne).
let couleurs = new Map();
const traffic = env('PRIM_API_KEY') ? new InfoTrafic({ apiKey: env('PRIM_API_KEY'), log, couleurs: (id) => couleurs.get(id) ?? null }) : null;
if (traffic) {
  traffic.start();
  prim.bulk = traffic;
  const opendata = join(dirname(databasePath), 'opendata');
  const lireCouleurs = () => loadLineColors({ dir: opendata, log }).then((map) => { couleurs = map; }).catch((error) => log(`info trafic : couleurs des lignes indisponibles (${error.message})`));
  lireCouleurs();
  setInterval(lireCouleurs, 86_400_000).unref();
}
const planB = new PlanB({ prim, log });
const engine = new AlertEngine({ store, prim, push, planB, log });
engine.start(Number(env('ALERTS_INTERVAL_SECONDS', '300')) * 1000);

// Carte en temps réel : la requête globale de PRIM (tout le réseau) chaque minute le jour, toutes les 2 min 30 le soir,
// dans un fil à part (VEHICLES_INTERVAL_SECONDS : un rythme fixe à la place).
const vehicles = env('PRIM_API_KEY') && env('VEHICLES') !== 'off'
  ? startVehicleService({
    primKey: env('PRIM_API_KEY'),
    dir: join(dirname(databasePath), 'opendata'),
    interval: Number(env('VEHICLES_INTERVAL_SECONDS', '0')) * 1000 || null,
    log,
    // Ponctualité mesurée (passages aux arrêts), gardée en base pour « d'habitude +4 min à cette heure ».
    onPunctuality: (rows) => store.addPunctuality(rows),
  })
  : null;

// La météo de Paris pour la carte en relief (Open-Meteo, gardée 10 minutes).
const weather = new Weather({ log });

// Voix naturelles des annonces du guidage (OpenAI), gardées à côté de la base ; un plafond de caractères par jour.
const voices = env('OPENAI_API_KEY')
  ? new Voices({ apiKey: env('OPENAI_API_KEY'), dir: join(dirname(databasePath), 'voix'), dailyChars: Number(env('VOICE_DAILY_CHARS', '50000')) || 50_000, log })
  : null;
voices?.prepare().catch((error) => log(`voix : dossier indisponible (${error.message})`));

// Véhicules suivis sur l'écran verrouillé (Live Activity) : prochain arrêt et retard poussés à chaque changement.
const follows = vehicles ? new Follows({ vehicles, push, log }) : null;
follows?.start();

// Pont MCP : l'agent IA de l'utilisateur suit Claude en temps réel et lui envoie des instructions (sous /pont/).
// Permanent : sans session de Claude joignable, le pont en lance une par le déclencheur API de la tâche Claude Code
// « Pont » (son identifiant trig_… et son jeton : PONT_ROUTINE_ID et PONT_ROUTINE_TOKEN, écrits par serveur.yml).
const routineId = env('PONT_ROUTINE_ID');
const pont = env('PONT') === 'off'
  ? null
  : new Pont({ storage: stockagePont(join(dirname(databasePath), 'pont.db')) }, {
    HASH_INSTALLATION: env('PONT_HASH_INSTALLATION', HASH_INSTALLATION),
    // Jeton qui enregistre la clé d'une session de Claude : la CI le calcule du même secret (ci.yml, « pont_claude »).
    JETON_ADMIN: env('PRIM_API_KEY') ? createHash('sha256').update(`ligne-pont:${env('PRIM_API_KEY')}`).digest('hex') : null,
    ROUTINE_URL: routineId ? `https://api.anthropic.com/v1/claude_code/routines/${routineId}/fire` : null,
    ROUTINE_TOKEN: env('PONT_ROUTINE_TOKEN'),
    // L'adresse donnée aux sessions lancées : celle du serveur (Caddy, HTTPS), pas celle vue dans une requête.
    ADRESSE: env('DOMAIN') ? `https://${env('DOMAIN')}/pont` : null,
    LANCEMENTS_HEURE: env('PONT_LANCEMENTS_HEURE'),
    LANCEMENTS_JOUR: env('PONT_LANCEMENTS_JOUR'),
  }, { base: '/pont' });

const handle = createApp({
  pont,
  store,
  apple,
  engine,
  relay,
  vehicles,
  traffic,
  weather,
  follows,
  voices,
  config: {
    sessionDays: Number(env('SESSION_DAYS', '180')),
    trustProxy: env('TRUST_PROXY') === '1',
    contactEmail: env('CONTACT_EMAIL'),
    // Site web : l'API du navigateur passe par le relais avec le jeton de l'app (jamais envoyé au navigateur),
    // dans la limite d'un budget de requêtes PRIM par jour (le reste du quota reste à l'app iPhone).
    appToken: env('APP_TOKEN'),
    // Tableau de bord des statistiques (version TestFlight seulement) : sans clé, il n'existe pas.
    adminToken: env('ADMIN_TOKEN'),
    webBudget: Number(env('WEB_PRIM_BUDGET', '500')),
    // Enregistrements de trajets de la version de test, à côté de la base (hors de ses sauvegardes).
    recordingsDir: join(dirname(databasePath), 'enregistrements'),
    androidDir: join(dirname(databasePath), 'android'),
  },
  log,
});

const port = Number(env('PORT', '8080'));
const server = createServer(handle);
// Connexions gardées ouvertes un peu plus longtemps que Caddy, requêtes lentes coupées.
server.keepAliveTimeout = 65_000;
server.headersTimeout = 70_000;
server.requestTimeout = 30_000;
server.listen(port, () => {
  log(`Mon Réseau IDF : serveur prêt sur le port ${port} (app${clientIds.length > 1 ? 's' : ''} ${clientIds.join(', ')})`);
  if (!apple.canRevoke) log('Clé « Sign in with Apple » absente : la suppression de compte ne pourra pas révoquer l\'accès Apple.');
  log(prim.configured ? 'Info trafic PRIM : active pour les alertes.' : 'Pas de clé PRIM (PRIM_API_KEY) : alertes d\'après les signalements seulement.');
  log(push.configured ? 'Notifications Apple : actives.' : 'Notifications Apple non configurées : l\'app relève les alertes elle-même.');
  log(relay ? 'Relais PRIM : actif (cache commun, partage de trajet).' : 'Relais PRIM inactif (pas de PRIM_API_KEY).');
  log(existsSync(new URL('../public/index.html', import.meta.url)) ? 'Site web : servi à la même adresse.' : 'Site web : pas encore construit (dossier public/ vide).');
  log(voices ? `Voix naturelles (OpenAI) : actives, au plus ${voices.dailyChars} caractères par jour.` : 'Pas de clé OpenAI (OPENAI_API_KEY) : les annonces gardent la voix de l\'iPhone.');
});

let lastDecay = new Date().toISOString().slice(0, 10);
// Les sessions expirées sont effacées toutes les heures.
const cleanup = setInterval(() => {
  store.kvCleanup(Date.now());
  if (relay) log(`PRIM aujourd'hui (${relay.usage.day}) : ${relay.usage.upstream} requêtes envoyées pour ${relay.usage.served} servies (le reste vient du cache)`);
  const map = vehicles?.state;
  if (map?.usage) {
    const observed = map.snapshot?.vehicles.filter((v) => v.observed).length ?? 0;
    log(`Carte : ${map.usage.requests} requêtes à PRIM aujourd'hui (${map.usage.failures} en échec)${map.usage.fallback ? ', en secours ligne par ligne (réponse globale de PRIM vide)' : ''}, ${map.snapshot?.vehicles.length ?? 0} véhicules placés dont ${observed} recalés par des voyageurs, ${map.served} vues, ${map.probes} positions et ${map.crowding} affluences de voyageurs dans l'heure`);
    map.served = 0;
    map.probes = 0;
    map.crowding = 0;
  }
  if (voices) {
    const stats = voices.drainStats();
    if (stats.generated || stats.cached || stats.failed) {
      log(`Voix : ${stats.generated} annonce(s) générée(s), ${stats.cached} servie(s) depuis le disque${stats.failed ? `, ${stats.failed} en échec` : ''} dans l'heure ; ${stats.chars} caractères sur ${stats.dailyChars} aujourd'hui`);
    }
  }
  if (follows) {
    const stats = follows.drainStats();
    if (stats.follows || stats.sent || stats.failed) {
      log(`Suivi sur l'écran verrouillé : ${stats.follows} véhicule(s) suivi(s), ${stats.sent} mise(s) à jour envoyée(s) dans l'heure${stats.failed ? `, ${stats.failed} en échec` : ''}`);
    }
  }
  // Ponctualité : une fois par jour, l'ancien pèse 3 % de moins.
  const day = new Date().toISOString().slice(0, 10);
  if (day !== lastDecay) {
    lastDecay = day;
    store.decayPunctuality(0.97);
  }
  // Statistiques d'utilisation : gardées 13 mois.
  const purged = store.purgeStats(Date.now() - STATS_RETENTION);
  if (purged) log(`${purged} statistique(s) de plus de 13 mois effacée(s)`);
  const removed = store.deleteExpiredSessions(Date.now());
  if (removed) log(`${removed} session(s) expirée(s) effacée(s)`);
  store.optimize();
}, 3600_000);
cleanup.unref();

function stop(signal) {
  log(`${signal} : arrêt`);
  engine.stop();
  vehicles?.stop();
  follows?.stop();
  push.close();
  server.close(() => {
    store.close();
    process.exit(0);
  });
  setTimeout(() => process.exit(0), 5000).unref();
}
process.on('SIGTERM', () => stop('SIGTERM'));
process.on('SIGINT', () => stop('SIGINT'));
