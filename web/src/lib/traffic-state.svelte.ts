// L'info trafic chargée par l'onglet Trafic et la page d'une ligne : l'état officiel (métro, RER, train, tram) et
// l'info trafic de toutes les lignes, gardés une minute pour passer d'un écran à l'autre sans attendre.
import { app } from './app.svelte.ts';
import { ApiError } from './api.ts';
import type { TrafficFeed } from './traffic.ts';
import type { LineStatus } from './types.ts';

const FRESH = 55_000;

class TrafficState {
  /** L'état officiel des lignes (null : pas encore chargé). */
  statuses = $state<LineStatus[] | null>(null);
  /** L'info trafic de toutes les lignes (null : en démo, ou pas encore là). */
  feed = $state<TrafficFeed | null>(null);
  failure = $state<string | null>(null);
  updated = $state(0);
  private demo: boolean | null = null;
  private pending: Promise<void> | null = null;

  /** Recharge si les données ont plus d'une minute (ou toujours avec force), une seule requête à la fois. */
  load(force = false): Promise<void> {
    if (this.demo !== app.demo) {
      this.demo = app.demo;
      this.statuses = null;
      this.feed = null;
      this.updated = 0;
    }
    if (this.pending) return this.pending;
    if (!force && this.updated && Date.now() - this.updated < FRESH) return Promise.resolve();
    this.pending = this.fetch().finally(() => { this.pending = null; });
    return this.pending;
  }

  private async fetch() {
    const service = app.service;
    const [statuses, feed] = await Promise.allSettled([service.traffic(), service.trafficFeed()]);
    if (statuses.status === 'fulfilled') {
      this.statuses = statuses.value;
      this.failure = null;
    } else {
      this.failure = statuses.reason instanceof ApiError ? statuses.reason.message : 'Info trafic indisponible pour le moment.';
      this.statuses = this.statuses ?? [];
    }
    // L'info trafic de toutes les lignes en panne : on garde la précédente plutôt que rien.
    if (feed.status === 'fulfilled') this.feed = feed.value;
    this.updated = Date.now();
  }
}

export const traffic = new TrafficState();
