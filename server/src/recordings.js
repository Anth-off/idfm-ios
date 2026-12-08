// Les enregistrements de trajets de la version de test (TestFlight) : capteurs de l'iPhone, GPS, décisions du guidage
// et repères donnés par le voyageur (« à quai », « départ »…), pour régler la localisation sur de vrais trajets.
// L'app les envoie par tranches compressées (quelques minutes chacune), sous le compte qui les a faits ; ils restent
// sur le disque du serveur, hors de la base et de ses sauvegardes, jusqu'à ce que ce compte les efface (ou soit
// supprimé). La version App Store n'a pas l'enregistreur : elle n'envoie jamais rien ici.
import { existsSync, mkdirSync, readdirSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { HTTPError } from './http.js';

/** Une tranche : 5 minutes de capteurs, compressées (sous la limite de 5 Mo du proxy). */
export const PART_MAX_BYTES = 4 * 1024 * 1024;
/** Au plus ce nombre de tranches par enregistrement (plus de 80 heures). */
export const PARTS_MAX = 1000;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

/** L'identifiant d'un enregistrement (un UUID, en minuscules) ; null s'il est illisible. */
export function recordingId(value) {
  const id = typeof value === 'string' ? value.toLowerCase() : '';
  return UUID.test(id) ? id : null;
}

/** Le numéro d'une tranche (0, 1, 2…) ; null s'il est illisible. */
export function partNumber(value) {
  if (typeof value !== 'string' || !/^\d{1,4}$/.test(value)) return null;
  const part = Number(value);
  return part < PARTS_MAX ? part : null;
}

export class Recordings {
  /**
   * `dir` : le dossier des enregistrements ; `accountQuota` et `totalQuota` : la place au plus pour un compte et pour
   * tous (octets), pour qu'un envoi sans fin ne remplisse pas le disque du serveur.
   */
  constructor({ dir, accountQuota = 2 * 1024 ** 3, totalQuota = 8 * 1024 ** 3, now = () => Date.now() }) {
    this.dir = dir;
    this.accountQuota = accountQuota;
    this.totalQuota = totalQuota;
    this.now = now;
    this.total = null;
  }

  folder(userId) {
    if (!UUID.test(userId)) throw new Error('compte illisible');
    return join(this.dir, userId);
  }

  /** Les enregistrements d'un compte : identifiant, tranches reçues, taille et dernier envoi. */
  list(userId) {
    const folder = this.folder(userId);
    if (!existsSync(folder)) return [];
    return readdirSync(folder)
      .filter((id) => UUID.test(id))
      .map((id) => {
        const parts = readdirSync(join(folder, id)).filter((name) => /^\d{4}\.z$/.test(name));
        let bytes = 0;
        let updatedAt = 0;
        for (const name of parts) {
          const info = statSync(join(folder, id, name));
          bytes += info.size;
          updatedAt = Math.max(updatedAt, info.mtimeMs);
        }
        return { id, parts: parts.map((name) => Number(name.slice(0, 4))).sort((a, b) => a - b), bytes, updatedAt: Math.round(updatedAt) };
      })
      .sort((a, b) => b.updatedAt - a.updatedAt);
  }

  /** La place prise par un compte (octets). */
  usage(userId) {
    return this.list(userId).reduce((sum, recording) => sum + recording.bytes, 0);
  }

  /** La place prise par tous les comptes (octets), recomptée au premier envoi puis tenue à jour. */
  totalUsage() {
    if (this.total === null) {
      this.total = 0;
      if (existsSync(this.dir)) {
        for (const userId of readdirSync(this.dir).filter((name) => UUID.test(name))) this.total += this.usage(userId);
      }
    }
    return this.total;
  }

  /** Garde une tranche (la même tranche renvoyée remplace la précédente : l'envoi peut être repris sans doublon). */
  store(userId, id, part, data) {
    if (!data.length) throw new HTTPError(400, 'empty_part', 'Tranche vide');
    if (data.length > PART_MAX_BYTES) throw new HTTPError(413, 'too_large', 'Tranche trop volumineuse');
    const folder = join(this.folder(userId), id);
    const file = join(folder, `${String(part).padStart(4, '0')}.z`);
    const previous = existsSync(file) ? statSync(file).size : 0;
    const growth = data.length - previous;
    if (this.usage(userId) + growth > this.accountQuota) {
      throw new HTTPError(507, 'quota', 'Plus de place pour vos enregistrements : effacez-en quelques-uns.');
    }
    if (this.totalUsage() + growth > this.totalQuota) {
      throw new HTTPError(507, 'quota', 'Plus de place sur le serveur pour les enregistrements.');
    }
    mkdirSync(folder, { recursive: true });
    const temporary = `${file}.${process.pid}.${this.now()}.tmp`;
    writeFileSync(temporary, data);
    renameSync(temporary, file);
    this.total = this.totalUsage() + growth;
    return { id, part, bytes: data.length };
  }

  /** Efface un enregistrement ; faux s'il n'existait pas. */
  remove(userId, id) {
    const folder = join(this.folder(userId), id);
    if (!existsSync(folder)) return false;
    rmSync(folder, { recursive: true, force: true });
    this.total = null;
    return true;
  }

  /** Efface tous les enregistrements d'un compte (compte supprimé). */
  removeAccount(userId) {
    rmSync(this.folder(userId), { recursive: true, force: true });
    this.total = null;
  }
}

/** Le corps brut d'une requête (une tranche compressée), au plus `max` octets. */
export async function readBytes(req, max) {
  const declared = Number(req.headers['content-length']);
  if (Number.isFinite(declared) && declared > max) throw new HTTPError(413, 'too_large', 'Tranche trop volumineuse');
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > max) throw new HTTPError(413, 'too_large', 'Tranche trop volumineuse');
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}
