// Sonde de la carte en temps réel, côté bus : ce que l'app reçoit vraiment (liste des véhicules, puis la fiche de
// chacun), demandé de l'intérieur du serveur avec le jeton de l'app (il ne passe pas par le journal). Combien de bus
// n'ont qu'un arrêt à venir (la fiche dit alors vite « Prochain arrêt inconnu »), s'ils s'arrêtent parfois sur leur
// trajectoire, et le détail d'une ligne (le 68 par défaut). Des données de transport publiques ; aucune requête à
// PRIM (pas de quota). Sur le serveur, sans même que ce fichier y soit déployé :
//   docker compose exec -T api node --input-type=module - < src/sonde-carte.js
const port = process.env.PORT || 8080;
const token = process.env.APP_TOKEN || '';
const wantedLine = process.env.SONDE_LIGNE || '68';
const base = `http://127.0.0.1:${port}`;

async function get(path) {
  const response = await fetch(`${base}${path}`, { headers: { 'x-ligne-token': token }, signal: AbortSignal.timeout(20_000) });
  if (!response.ok) return null;
  return response.json();
}

function decode(encoded) {
  const out = [];
  let lon = 0;
  let lat = 0;
  for (let i = 0; i < encoded.length; i += 2) {
    lon += encoded[i];
    lat += encoded[i + 1];
    out.push([lon / 1e5, lat / 1e5]);
  }
  return out;
}

function meters(a, b) {
  const kx = 111_320 * Math.cos((a[1] * Math.PI) / 180);
  return Math.hypot((b[0] - a[0]) * kx, (b[1] - a[1]) * 111_320);
}

const list = await get('/v1/vehicles?bbox=2.22,48.80,2.47,48.93&modes=bus&limit=1500&horizon=180');
if (!list) {
  console.log('- Carte en temps réel : pas de réponse');
  process.exit(0);
}
const now = list.at;
const buses = list.vehicles;
console.log(`- ${buses.length} bus dans Paris et autour (données de ${Math.max(0, now - list.updated)} s)`);

// La trajectoire : des segments de 10 s ; à l'arrêt quand le bus avance de moins de 2 m.
let segments = 0;
let still = 0;
let withStop = 0;
for (const bus of buses) {
  const points = decode(bus.p);
  let stops = 0;
  for (let i = 1; i < points.length; i++) {
    segments += 1;
    if (meters(points[i - 1], points[i]) < 2) {
      still += 1;
      stops += 1;
    }
  }
  if (stops) withStop += 1;
}
console.log(`- trajectoires : ${still} segments de 10 s à l'arrêt sur ${segments} ; ${withStop} bus sur ${buses.length} s'arrêtent au moins une fois en 3 minutes`);

// Le tracé exact (g) et les positions clés le long de lui (k : instant, part du tracé) : deux clés de suite à la même
// part, c'est un arrêt (le bus y attend entre son arrivée et son départ).
let exact = 0;
let points = 0;
let dwells = 0;
let dwellSeconds = 0;
for (const bus of buses) {
  if (!Array.isArray(bus.g) || !Array.isArray(bus.k)) continue;
  exact += 1;
  points += bus.g.length / 2;
  for (let i = 2; i + 1 < bus.k.length; i += 2) {
    if (bus.k[i + 1] === bus.k[i - 1] && bus.k[i] > bus.k[i - 2]) {
      dwells += 1;
      dwellSeconds += bus.k[i] - bus.k[i - 2];
    }
  }
}
console.log(`- tracé exact : ${exact} bus sur ${buses.length}` + (exact
  ? `, ${Math.round(points / exact)} points de tracé en moyenne ; ${dwells} arrêts dans les 3 minutes à venir` +
    (dwells ? `, ${Math.round(dwellSeconds / dwells)} s en moyenne` : '')
  : ' (serveur pas encore à jour)'));

// Les fiches : combien d'arrêts à venir ?
const sample = buses.slice(0, 400);
const counts = { 0: 0, 1: 0, '2-3': 0, '4+': 0 };
let soonUnknown = 0;
const ofLine = [];
for (const bus of sample) {
  const detail = await get(`/v1/vehicle?id=${encodeURIComponent(bus.id)}`);
  if (!detail) continue;
  const ahead = detail.calls.filter((c) => c.at > now - 30);
  const n = ahead.length;
  counts[n === 0 ? 0 : n === 1 ? 1 : n <= 3 ? '2-3' : '4+'] += 1;
  if (n <= 1) soonUnknown += 1;
  if (list.lines[bus.line]?.code === wantedLine) ofLine.push({ bus, detail });
}
console.log(`- fiches de ${sample.length} bus : arrêts à venir 0 → ${counts[0]}, 1 → ${counts[1]}, 2 à 3 → ${counts['2-3']}, 4 et plus → ${counts['4+']} ;`
  + ` ${soonUnknown} fiches diront bientôt « Prochain arrêt inconnu »`);

// Le détail de la ligne étudiée (bus de la zone seulement).
for (const { bus, detail } of ofLine.slice(0, 8)) {
  const rel = (t) => `${t - now >= 0 ? '+' : ''}${t - now} s`;
  const calls = detail.calls.slice(0, 8).map((c) => `${c.name} ${rel(c.at)}${c.arr !== undefined ? ` (arrivée ${rel(c.arr)})` : ''}`).join(' · ');
  const points = decode(bus.p);
  const moves = points.slice(1).map((p, i) => Math.round(meters(points[i], p))).join(',');
  console.log(`- bus ${wantedLine} vers ${detail.dest} : prochain ${bus.next} ${rel(bus.nextAt)}${detail.prev ? `, vient de ${detail.prev.name} ${rel(detail.prev.at)}` : ''}`);
  console.log(`  - arrêts (${detail.calls.length}) : ${calls || 'aucun'}`);
  console.log(`  - mètres parcourus par tranche de 10 s : ${moves}`);
}
if (!ofLine.length) console.log(`- aucun bus ${wantedLine} parmi les ${sample.length} premiers`);
