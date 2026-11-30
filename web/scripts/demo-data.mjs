// Le trajet de démo de l'app iPhone (une vraie réponse PRIM, Oberkampf → La Défense), nettoyé par les
// mêmes règles que l'API du serveur, pour l'app web sans accès PRIM. `npm run demo-data` le régénère.
import { readFileSync, writeFileSync } from 'node:fs';
import { journeys } from '../../server/src/navitia.js';

const source = new URL('../../Packages/LigneCore/Sources/LigneCore/Resources/demo-journeys.json', import.meta.url);
const target = new URL('../src/lib/demo-journeys.json', import.meta.url);
const mapped = journeys(JSON.parse(readFileSync(source, 'utf8')));
writeFileSync(target, `${JSON.stringify({ journeys: mapped })}\n`);
console.log(`${mapped.length} itinéraires de démo écrits dans src/lib/demo-journeys.json`);
