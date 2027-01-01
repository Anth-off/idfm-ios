// Canal Android privé. Seule la clé publique du poste de distribution est présente sur le serveur.
// La clé de signature de l'application et celle de publication restent indépendantes.
import { createHash, createPublicKey, verify } from 'node:crypto';
import { createReadStream, existsSync, readFileSync } from 'node:fs';
import { appendFile, open, rename, rm, stat, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { HTTPError, RateLimiter } from './http.js';
import { isPassOwner } from './pass.js';
import { ANDROID_DEVICE } from './pairing.js';
import { readBytes } from './recordings.js';

const PART = 4 * 1024 * 1024;
const MAX_SIZE = 200 * 1024 * 1024;
const digest = data => createHash('sha256').update(data).digest('hex');
const denied = () => new HTTPError(403, 'private_update', 'Accès privé indisponible.');
const invalid = () => new HTTPError(400, 'invalid_update', 'Mise à jour invalide.');
const conflict = () => new HTTPError(409, 'changed_update', 'Version ou tranche inattendue.');
const unavailable = () => new HTTPError(503, 'no_update', 'Canal privé indisponible.');

function publication(headers, key, now) {
  const descriptor = headers['x-android-update'] ?? '';
  const signature = headers['x-android-signature'] ?? '';
  if (!descriptor || descriptor.length > 1200 || signature.length !== 86 ||
      !verify(null, Buffer.from(descriptor), key, Buffer.from(signature, 'base64url'))) throw denied();
  let payload;
  try { payload = JSON.parse(Buffer.from(descriptor, 'base64url').toString('utf8')); }
  catch { throw invalid(); }
  const { packageName, versionName, versionCode, size, sha256, offset, partHash, expires } = payload ?? {};
  if (packageName !== 'com.anthoff.ligne' || typeof versionName !== 'string' || versionName.length > 32 ||
      !/^\d+\.\d+\.\d+$/.test(versionName) || !Number.isSafeInteger(versionCode) || versionCode < 1 ||
      versionCode > 2100000000 || !Number.isInteger(size) || size < 1 || size > MAX_SIZE ||
      !Number.isInteger(offset) || offset < 0 || offset >= size || offset % PART !== 0 ||
      ![sha256, partHash].every(value => typeof value === 'string' && /^[a-f0-9]{64}$/.test(value))) throw invalid();
  if (!Number.isSafeInteger(expires) || expires <= now || expires > now + 30 * 60_000) throw denied();
  return { release: { packageName, versionName, versionCode, size, sha256 }, offset, partHash };
}

export function androidRoutes({ store, config, authenticate, requireAppToken, now }) {
  const dir = config.androidDir;
  const settings = dir && join(dir, 'canal.json');
  if (!settings || !existsSync(settings)) return {};
  const { publicKey, audience } = JSON.parse(readFileSync(settings, 'utf8'));
  const key = createPublicKey({ format: 'der', type: 'spki', key: Buffer.from(publicKey, 'base64') });
  if (key.asymmetricKeyType !== 'ed25519' || !['owner', 'paired'].includes(audience)) throw unavailable();

  const current = join(dir, 'version.json');
  const staged = join(dir, 'envoi.part');
  const latest = () => existsSync(current) ? JSON.parse(readFileSync(current, 'utf8')) : null;
  const path = release => join(dir, release.sha256 + '.apk');
  const limit = new RateLimiter({ max: 10, windowMs: 60 * 60_000, now });
  let uploading = false;
  let transfer = null;

  function access(req) {
    requireAppToken(req);
    const { user, tokenHash } = authenticate(req);
    if (store.session(tokenHash)?.device !== ANDROID_DEVICE ||
        (audience === 'owner' && !isPassOwner(store, user.id))) throw denied();
    const update = latest();
    if (!update) throw unavailable();
    return { update, user };
  }

  return {
    'GET /v1/android/update': req => ({ status: 200, body: access(req).update }),
    'GET /v1/android/apk': async (req, url) => {
      const { update, user } = access(req);
      if (url.searchParams.get('version') !== String(update.versionCode)) throw conflict();
      if (!limit.allow(user.id)) throw new HTTPError(429, 'rate_limited', 'Réessayez plus tard.');
      const file = await open(path(update), 'r').catch(() => { throw unavailable(); });
      if ((await file.stat()).size !== update.size) {
        await file.close();
        throw unavailable();
      }
      return { status: 200, stream: file.createReadStream(), size: update.size };
    },
    'PUT /v1/android/publication': async req => {
      const { release, offset, partHash } = publication(req.headers, key, now());
      if (uploading) throw conflict();
      uploading = true;
      try {
        const previous = latest();
        if (previous && release.versionCode <= previous.versionCode) throw conflict();
        const part = await readBytes(req, PART);
        if (part.length !== Math.min(PART, release.size - offset) || digest(part) !== partHash) throw invalid();
        // Tout recommence à zéro après un redémarrage ou une interruption de l'envoi.
        const identity = JSON.stringify(release);
        if (offset === 0) {
          await writeFile(staged, part, { mode: 0o600 });
          transfer = identity;
        } else {
          if (transfer !== identity || (await stat(staged)).size !== offset) throw conflict();
          await appendFile(staged, part);
        }
        if (offset + part.length < release.size) return { status: 202, body: { received: offset + part.length } };
        const hash = createHash('sha256');
        for await (const block of createReadStream(staged)) hash.update(block);
        if (hash.digest('hex') !== release.sha256) throw invalid();
        // Les téléchargements en cours gardent leur descripteur. Un lecteur voit l'ancien ou le nouveau fichier.
        await rename(staged, path(release));
        await writeFile(current + '.part', identity, { mode: 0o600 });
        await rename(current + '.part', current);
        transfer = null;
        if (previous && previous.sha256 !== release.sha256) await rm(path(previous), { force: true }).catch(() => {});
        return { status: 201, body: release };
      } finally {
        uploading = false;
      }
    },
  };
}
