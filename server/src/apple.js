// « Se connecter avec Apple » côté serveur : vérification du jeton d'identité (signature RS256 avec les clés
// publiques d'Apple), et, si une clé « Sign in with Apple » est configurée, échange du code d'autorisation
// contre un jeton de rafraîchissement et sa révocation à la suppression du compte (exigé par Apple).
import { createHash, createPrivateKey, createPublicKey, sign as cryptoSign, verify as cryptoVerify } from 'node:crypto';

export const APPLE_ISSUER = 'https://appleid.apple.com';
const KEYS_URL = 'https://appleid.apple.com/auth/keys';
const TOKEN_URL = 'https://appleid.apple.com/auth/token';
const REVOKE_URL = 'https://appleid.apple.com/auth/revoke';

export class AuthError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

export function base64url(input) {
  return Buffer.from(input).toString('base64url');
}

function decodeJSON(part) {
  try {
    return JSON.parse(Buffer.from(part, 'base64url').toString('utf8'));
  } catch {
    throw new AuthError('invalid_token', 'Jeton Apple illisible');
  }
}

export function sha256hex(text) {
  return createHash('sha256').update(text).digest('hex');
}

export class AppleAuth {
  /**
   * @param {object} options
   * @param {string[]} options.clientIds identifiants acceptés (bundle ID de l'app)
   * @param {string} [options.teamId] identifiant d'équipe Apple
   * @param {string} [options.keyId] identifiant de la clé « Sign in with Apple »
   * @param {string} [options.privateKey] la clé (.p8, PEM)
   */
  constructor({ clientIds, teamId = null, keyId = null, privateKey = null, fetch = globalThis.fetch, now = () => Date.now() }) {
    this.clientIds = clientIds;
    this.teamId = teamId;
    this.keyId = keyId;
    this.privateKey = privateKey ? createPrivateKey(privateKey) : null;
    this.fetch = fetch;
    this.now = now;
    this.keys = null;
    this.keysFetchedAt = 0;
    this.secrets = new Map();
  }

  /** Révocation possible (clé configurée) ? */
  get canRevoke() {
    return Boolean(this.privateKey && this.teamId && this.keyId);
  }

  async publicKey(kid) {
    const now = this.now();
    const stale = !this.keys || now - this.keysFetchedAt > 3600_000;
    const unknown = this.keys && !this.keys.has(kid) && now - this.keysFetchedAt > 60_000;
    if (stale || unknown) {
      const response = await this.fetch(KEYS_URL);
      if (!response.ok) throw new AuthError('apple_unavailable', 'Les serveurs d\'Apple ne répondent pas, réessayez');
      const body = await response.json();
      this.keys = new Map((body.keys ?? []).map((jwk) => [jwk.kid, createPublicKey({ key: jwk, format: 'jwk' })]));
      this.keysFetchedAt = now;
    }
    const key = this.keys.get(kid);
    if (!key) throw new AuthError('invalid_token', 'Jeton Apple signé par une clé inconnue');
    return key;
  }

  /**
   * Vérifie un jeton d'identité Apple et renvoie ses informations (sub, email, aud…).
   * @param {string} token le jeton reçu par l'app
   * @param {string} [rawNonce] le nonce choisi par l'app (le jeton en contient l'empreinte SHA-256)
   */
  async verifyIdentityToken(token, rawNonce) {
    if (typeof token !== 'string') throw new AuthError('invalid_token', 'Jeton Apple manquant');
    const parts = token.split('.');
    if (parts.length !== 3) throw new AuthError('invalid_token', 'Jeton Apple illisible');
    const header = decodeJSON(parts[0]);
    const claims = decodeJSON(parts[1]);
    if (header.alg !== 'RS256') throw new AuthError('invalid_token', 'Jeton Apple : algorithme inattendu');
    const key = await this.publicKey(header.kid);
    const valid = cryptoVerify('RSA-SHA256', Buffer.from(`${parts[0]}.${parts[1]}`), key, Buffer.from(parts[2], 'base64url'));
    if (!valid) throw new AuthError('invalid_token', 'Jeton Apple : signature invalide');
    if (claims.iss !== APPLE_ISSUER) throw new AuthError('invalid_token', 'Jeton Apple : émetteur inattendu');
    const audiences = Array.isArray(claims.aud) ? claims.aud : [claims.aud];
    if (!audiences.some((aud) => this.clientIds.includes(aud))) {
      throw new AuthError('invalid_token', 'Jeton Apple destiné à une autre app');
    }
    const nowSeconds = Math.floor(this.now() / 1000);
    if (typeof claims.exp !== 'number' || claims.exp < nowSeconds - 60) throw new AuthError('expired_token', 'Jeton Apple expiré, reconnectez-vous');
    if (typeof claims.iat === 'number' && claims.iat > nowSeconds + 300) throw new AuthError('invalid_token', 'Jeton Apple daté du futur');
    if (typeof claims.sub !== 'string' || claims.sub.length === 0) throw new AuthError('invalid_token', 'Jeton Apple sans identifiant');
    // Le nonce protège contre la réutilisation d'un jeton intercepté.
    if (claims.nonce !== undefined || rawNonce !== undefined) {
      if (typeof rawNonce !== 'string' || claims.nonce !== sha256hex(rawNonce)) {
        throw new AuthError('invalid_token', 'Jeton Apple : nonce différent');
      }
    }
    return { ...claims, clientId: audiences.find((aud) => this.clientIds.includes(aud)) };
  }

  /** Le « client secret » (JWT ES256 signé avec la clé .p8) qu'Apple demande pour échanger ou révoquer. */
  clientSecret(clientId) {
    if (!this.canRevoke) return null;
    const cached = this.secrets.get(clientId);
    const nowSeconds = Math.floor(this.now() / 1000);
    if (cached && cached.exp - nowSeconds > 86400) return cached.value;
    const exp = nowSeconds + 30 * 86400;
    const header = { alg: 'ES256', kid: this.keyId, typ: 'JWT' };
    const payload = { iss: this.teamId, iat: nowSeconds, exp, aud: APPLE_ISSUER, sub: clientId };
    const input = `${base64url(JSON.stringify(header))}.${base64url(JSON.stringify(payload))}`;
    const signature = cryptoSign('sha256', Buffer.from(input), { key: this.privateKey, dsaEncoding: 'ieee-p1363' });
    const value = `${input}.${base64url(signature)}`;
    this.secrets.set(clientId, { value, exp });
    return value;
  }

  async post(url, params) {
    const response = await this.fetch(url, {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: new URLSearchParams(params).toString(),
      signal: AbortSignal.timeout(8000),
    });
    return response;
  }

  /** Échange le code d'autorisation contre un jeton de rafraîchissement (null si impossible). */
  async exchangeCode(code, clientId) {
    const secret = this.clientSecret(clientId);
    if (!secret || typeof code !== 'string' || code.length === 0) return null;
    try {
      const response = await this.post(TOKEN_URL, { client_id: clientId, client_secret: secret, code, grant_type: 'authorization_code' });
      if (!response.ok) return null;
      const body = await response.json();
      return typeof body.refresh_token === 'string' ? body.refresh_token : null;
    } catch {
      return null;
    }
  }

  /** Révoque l'accès de l'app au compte Apple (à la suppression du compte). */
  async revoke(refreshToken, clientId) {
    const secret = this.clientSecret(clientId);
    if (!secret || !refreshToken) return false;
    try {
      const response = await this.post(REVOKE_URL, {
        client_id: clientId, client_secret: secret, token: refreshToken, token_type_hint: 'refresh_token',
      });
      return response.ok;
    } catch {
      return false;
    }
  }
}
