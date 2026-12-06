// Notifications sur l'iPhone (Apple Push Notification service), en HTTP/2 avec un jeton ES256
// signé par la clé Apple (.p8) qui a le service APNs.
import http2 from 'node:http2';
import { createPrivateKey, sign } from 'node:crypto';

const HOSTS = { production: 'https://api.push.apple.com', sandbox: 'https://api.sandbox.push.apple.com' };

export class APNs {
  constructor({ teamId = null, keyId = null, privateKey = null, topic, now = () => Date.now() }) {
    this.teamId = teamId;
    this.keyId = keyId;
    this.key = privateKey ? createPrivateKey(privateKey) : null;
    this.topic = topic;
    this.now = now;
    this.cached = null;
    this.sessions = new Map();
  }

  get configured() {
    return Boolean(this.key && this.teamId && this.keyId && this.topic);
  }

  /** Jeton du fournisseur, renouvelé toutes les 50 minutes (Apple le refuse au-delà d'une heure). */
  token() {
    const nowSeconds = Math.floor(this.now() / 1000);
    if (this.cached && nowSeconds - this.cached.iat < 3000) return this.cached.value;
    const part = (object) => Buffer.from(JSON.stringify(object)).toString('base64url');
    const input = `${part({ alg: 'ES256', kid: this.keyId })}.${part({ iss: this.teamId, iat: nowSeconds })}`;
    const signature = sign('sha256', Buffer.from(input), { key: this.key, dsaEncoding: 'ieee-p1363' }).toString('base64url');
    this.cached = { value: `${input}.${signature}`, iat: nowSeconds };
    return this.cached.value;
  }

  session(environment) {
    const host = HOSTS[environment] ?? HOSTS.production;
    let session = this.sessions.get(host);
    if (!session || session.closed || session.destroyed) {
      session = http2.connect(host);
      session.on('error', () => this.sessions.delete(host));
      session.on('goaway', () => this.sessions.delete(host));
      session.on('close', () => this.sessions.delete(host));
      session.unref();
      this.sessions.set(host, session);
    }
    return session;
  }

  /** Envoie une alerte à un appareil ; `gone` : l'appareil n'existe plus, à oublier. */
  send(device, alert) {
    const payload = JSON.stringify({
      aps: { alert: { title: alert.title, body: alert.body }, sound: 'default', 'thread-id': alert.kind },
      alertId: alert.id,
      kind: alert.kind,
      // Plan B : de quoi ouvrir l'itinéraire de remplacement d'un toucher (gares de départ et d'arrivée, lignes évitées).
      ...(alert.planB ? { planB: { origin: alert.planB.origin, destination: alert.planB.destination, avoid: alert.planB.avoid } } : {}),
    });
    return this.post(device, { 'apns-topic': this.topic, 'apns-push-type': 'alert', 'apns-priority': '10' }, payload);
  }

  /**
   * Met à jour (ou termine) une Live Activity par son jeton : `state` remplace son contenu. `gone` : la Live Activity
   * n'existe plus (fermée sur l'iPhone), à oublier.
   */
  sendActivity(device, options) {
    const { headers, payload } = activityRequest(this.topic, options, Math.floor(this.now() / 1000));
    return this.post(device, headers, payload);
  }

  post(device, headers, payload) {
    if (!this.configured) return Promise.resolve({ ok: false, status: 0, reason: 'non configuré' });
    return new Promise((resolve) => {
      let request;
      try {
        request = this.session(device.environment).request({
          ':method': 'POST',
          ':path': `/3/device/${device.token}`,
          authorization: `bearer ${this.token()}`,
          ...headers,
          'content-type': 'application/json',
        });
      } catch (error) {
        resolve({ ok: false, status: 0, reason: error.message });
        return;
      }
      let status = 0;
      let body = '';
      request.setEncoding('utf8');
      request.on('response', (headers) => { status = Number(headers[':status']); });
      request.on('data', (chunk) => { body += chunk; });
      request.on('end', () => {
        let reason = null;
        try { reason = JSON.parse(body).reason ?? null; } catch { reason = null; }
        resolve({ ok: status === 200, status, reason, gone: status === 410 || reason === 'BadDeviceToken' || reason === 'Unregistered' });
      });
      request.on('error', (error) => resolve({ ok: false, status: 0, reason: error.message }));
      request.setTimeout(10_000, () => {
        request.close();
        resolve({ ok: false, status: 0, reason: 'délai dépassé' });
      });
      request.end(payload);
    });
  }

  close() {
    for (const session of this.sessions.values()) session.close();
    this.sessions.clear();
  }
}

/**
 * La notification d'une Live Activity (ActivityKit) : sujet « <app>.push-type.liveactivity », contenu dans
 * `content-state` (les clés du ContentState de l'app), dates en secondes depuis 1970.
 */
export function activityRequest(topic, { event = 'update', state, priority = 5, staleDate = null, dismissalDate = null, alert = null }, nowSec) {
  const aps = { timestamp: nowSec, event, 'content-state': state };
  if (staleDate) aps['stale-date'] = staleDate;
  if (dismissalDate) aps['dismissal-date'] = dismissalDate;
  if (alert) aps.alert = alert;
  return {
    headers: {
      'apns-topic': `${topic}.push-type.liveactivity`,
      'apns-push-type': 'liveactivity',
      'apns-priority': String(priority === 10 ? 10 : 5),
      // iPhone injoignable (tunnel) : Apple garde la dernière mise à jour 5 minutes, la fin une heure.
      'apns-expiration': String(nowSec + (event === 'end' ? 3600 : 300)),
    },
    payload: JSON.stringify({ aps }),
  };
}
