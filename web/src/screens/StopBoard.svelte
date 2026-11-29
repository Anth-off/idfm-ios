<script lang="ts">
  import { onMount } from 'svelte';
  import { fly } from 'svelte/transition';
  import { flip } from 'svelte/animate';
  import { app } from '../lib/app.svelte.ts';
  import { ApiError } from '../lib/api.ts';
  import * as F from '../lib/format.ts';
  import type { Departure, Line } from '../lib/types.ts';
  import Icon from '../components/Icon.svelte';
  import LineBadge from '../components/LineBadge.svelte';
  import { mapController } from '../map/controller.ts';

  // Prochains départs d'une gare ou d'un arrêt, regroupés par ligne et direction, en temps réel.
  let { id, label }: { id: string; label: string } = $props();

  let departures = $state<Departure[] | null>(null);
  let failure = $state<string | null>(null);
  let now = $state(Date.now());
  let updated = $state(0);

  interface Group {
    key: string;
    line: Line;
    direction: string;
    times: Departure[];
  }

  const groups = $derived.by(() => {
    const map = new Map<string, Group>();
    for (const d of departures ?? []) {
      if (d.time < now - 30_000) continue;
      const key = `${d.line.id ?? d.line.code}|${d.direction}`;
      const group = map.get(key) ?? { key, line: d.line, direction: d.direction, times: [] };
      group.times.push(d);
      map.set(key, group);
    }
    const rank: Record<string, number> = { metro: 0, rer: 1, train: 2, tram: 3, cable: 4, bus: 5, other: 6 };
    return [...map.values()]
      .map((g) => ({ ...g, times: g.times.sort((a, b) => a.time - b.time).slice(0, 3) }))
      .sort((a, b) => (rank[a.line.mode] - rank[b.line.mode]) || a.line.code.localeCompare(b.line.code, 'fr', { numeric: true }) || a.times[0].time - b.times[0].time);
  });

  async function load() {
    try {
      departures = await app.service.departures(id, null, 30);
      failure = null;
      updated = Date.now();
    } catch (error) {
      failure = error instanceof ApiError ? error.message : 'Départs indisponibles pour le moment.';
      departures = departures ?? [];
    }
  }

  onMount(() => {
    mapController.clearRoute();
    load();
    const tick = setInterval(() => { now = Date.now(); }, 10_000);
    const refresh = setInterval(() => { if (document.visibilityState === 'visible') load(); }, 45_000);
    return () => {
      clearInterval(tick);
      clearInterval(refresh);
    };
  });

  $effect(() => {
    // Le lieu cherché est connu par son nom ; la carte le montre s'il fait partie des récents.
    const place = app.saved.recents.find((p) => p.id === id) ?? null;
    mapController.showPlace(place);
    if (place?.lat && place.lon) mapController.flyTo([place.lat, place.lon], 15.5);
  });

  function goThere() {
    const place = app.saved.recents.find((p) => p.id === id);
    if (!place) return;
    app.search = { ...app.search, to: place };
    app.findJourneys();
    app.navigate({ name: 'results' });
  }
</script>

<div class="board">
  <header>
    <button class="icon-button" onclick={() => app.back()} aria-label="Retour"><Icon name="back" /></button>
    <div class="title">
      <p class="eyebrow">Prochains départs</p>
      <h2 class="display">{label || 'Arrêt'}</h2>
    </div>
    <button class="icon-button" onclick={load} aria-label="Actualiser"><Icon name="refresh" size={18} /></button>
  </header>

  {#if updated}
    <p class="updated muted"><span class="pulse"></span>Temps réel · mis à jour à {F.time(updated)}</p>
  {/if}

  {#if departures === null}
    {#each [0, 1, 2, 3] as i (i)}<div class="skeleton placeholder" style:animation-delay={`${i * 100}ms`}></div>{/each}
  {:else if failure && !departures.length}
    <div class="empty card"><Icon name="info" size={22} /><p>{failure}</p></div>
  {:else if !groups.length}
    <div class="empty card"><Icon name="clock" size={22} /><p>Aucun départ annoncé dans l'heure à cet arrêt.</p></div>
  {:else}
    <ul class="groups">
      {#each groups as group, i (group.key)}
        <li class="group card" animate:flip={{ duration: 300 }} in:fly={{ y: 12, duration: 320, delay: i * 40 }}>
          <LineBadge line={group.line} size="lg" />
          <div class="direction">
            <p class="strong">{group.direction}</p>
            {#if group.times[0].platform}<p class="muted small">Voie {group.times[0].platform}{group.times[0].mission ? ` · ${group.times[0].mission}` : ''}</p>{/if}
          </div>
          <div class="times">
            {#each group.times as d, k (d.time + d.direction + k)}
              <span class="time" class:first={k === 0} class:live={d.realtime}>
                {#if k === 0}
                  <span class="display">{F.countdown(d.time, now)}</span>
                {:else}
                  {F.time(d.time)}
                {/if}
              </span>
            {/each}
          </div>
        </li>
      {/each}
    </ul>
  {/if}

  {#if app.saved.recents.some((p) => p.id === id)}
    <button class="primary" onclick={goThere}><Icon name="navigate" size={17} /> Itinéraire vers {label}</button>
  {/if}
</div>

<style>
  .board {
    display: flex;
    flex-direction: column;
    gap: 12px;
    padding: 0 16px;
  }

  header {
    display: flex;
    align-items: center;
    gap: 12px;
    padding-top: 4px;
  }

  .title {
    flex: 1;
    min-width: 0;
  }

  h2 {
    font-size: 30px;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }

  .updated {
    display: flex;
    align-items: center;
    gap: 8px;
    font-size: 12px;
  }

  .pulse {
    width: 7px;
    height: 7px;
    border-radius: 50%;
    background: var(--live);
    animation: live-dot 1.6s ease-in-out infinite;
  }

  .placeholder {
    height: 74px;
  }

  .groups {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 8px;
  }

  .group {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 12px 14px;
  }

  .direction {
    flex: 1;
    min-width: 0;
  }

  .strong {
    font-weight: 700;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }

  .small {
    font-size: 12px;
  }

  .times {
    display: flex;
    align-items: baseline;
    gap: 10px;
    font-variant-numeric: tabular-nums;
    color: var(--muted);
    font-size: 13px;
    font-weight: 600;
  }

  .time.first .display {
    font-size: 24px;
    color: var(--text);
  }

  .time.first.live .display {
    color: var(--live);
  }

  .empty {
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 10px;
    text-align: center;
    color: var(--secondary);
    padding: 28px 20px;
  }
</style>
