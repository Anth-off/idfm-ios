// Données ouvertes d'Île-de-France Mobilités pour la carte en temps réel : lignes (mode, couleurs), arrêts de
// chaque ligne (positions) et tracés. Téléchargées une fois par jour (une centaine de Mo) et gardées sur le disque :
// un redémarrage du serveur ne les retélécharge pas.
import { mkdir, readFile, rename, stat, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { Network } from './vehicles.js';

const DATASETS = 'https://data.iledefrance-mobilites.fr/api/explore/v2.1/catalog/datasets';

export const SOURCES = {
  lines: `${DATASETS}/referentiel-des-lignes/exports/json?select=id_line,shortname_line,name_line,transportmode,networkname,colourweb_hexa,textcolourweb_hexa,status`,
  stops: `${DATASETS}/arrets-lignes/exports/json?select=id,stop_id,stop_name,stop_lon,stop_lat`,
  shapes: `${DATASETS}/traces-des-lignes-de-transport-en-commun-idfm/exports/geojson?select=route_id,shape`,
};

const DAY = 86_400_000;

/**
 * Un jeu de données : la copie du disque si elle a moins d'un jour, sinon téléchargé (et gardé). Si le
 * téléchargement échoue, l'ancienne copie sert encore.
 */
async function dataset(name, { dir, fetch, now, log }) {
  const file = join(dir, `${name}.json`);
  let age = Infinity;
  try {
    age = now() - (await stat(file)).mtimeMs;
  } catch {}
  if (age > DAY) {
    try {
      const response = await fetch(SOURCES[name], { headers: { accept: 'application/json' } });
      if (!response.ok) throw new Error(`HTTP ${response.status}`);
      const text = await response.text();
      JSON.parse(text); // une réponse tronquée ne remplace pas la bonne copie
      // Écrite à côté puis renommée : deux lectures en même temps (carte, couleurs des lignes) ne la corrompent pas.
      const temporaire = `${file}.${process.pid}.${Math.random().toString(36).slice(2)}`;
      await writeFile(temporaire, text);
      await rename(temporaire, file);
      log(`carte : données ouvertes « ${name} » téléchargées (${Math.round(text.length / 1e6)} Mo)`);
      return JSON.parse(text);
    } catch (error) {
      if (age === Infinity) throw new Error(`données ouvertes « ${name} » indisponibles : ${error.message}`);
      log(`carte : « ${name} » non téléchargées (${error.message}), copie d'il y a ${Math.round(age / 3_600_000)} h`);
    }
  }
  return JSON.parse(await readFile(file, 'utf8'));
}

/** Les couleurs des lignes (référentiel des lignes d'IDFM) : « line:IDFM:C01383 » → { color, textColor, name }. */
export async function loadLineColors({ dir, fetch = globalThis.fetch, now = () => Date.now(), log = () => {} }) {
  await mkdir(dir, { recursive: true });
  const lines = await dataset('lines', { dir, fetch, now, log });
  const hex = (value) => (/^[0-9a-f]{6}$/i.test(String(value ?? '')) ? String(value).toUpperCase() : null);
  const map = new Map();
  for (const line of lines ?? []) {
    if (!line?.id_line) continue;
    map.set(`line:IDFM:${line.id_line}`, { color: hex(line.colourweb_hexa), textColor: hex(line.textcolourweb_hexa), name: line.name_line ?? null });
  }
  return map;
}

/** Le réseau (lignes, arrêts, tracés) prêt pour placer les véhicules. */
export async function loadNetwork({ dir, fetch = globalThis.fetch, now = () => Date.now(), log = () => {} }) {
  await mkdir(dir, { recursive: true });
  const options = { dir, fetch, now, log };
  const lines = await dataset('lines', options);
  const stops = await dataset('stops', options);
  const shapes = await dataset('shapes', options);
  return new Network({ lines, stops, shapes: shapes?.features ?? [] });
}
