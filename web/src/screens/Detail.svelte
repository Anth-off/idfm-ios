<script lang="ts">
  import { onMount } from 'svelte';
  import { fly, slide } from 'svelte/transition';
  import { app } from '../lib/app.svelte.ts';
  import * as F from '../lib/format.ts';
  import * as geo from '../lib/geo.ts';
  import { guidance } from '../lib/guidance.svelte.ts';
  import * as live from '../lib/live.ts';
  import { alightingStop, boardingStop, destination, duration, meaningfulLegs, origin, transitLegs, shortDirection, type Leg } from '../lib/types.ts';
  import Icon from '../components/Icon.svelte';
  import LineBadge from '../components/LineBadge.svelte';
  import { mapController } from '../map/controller.ts';

  let { index }: { index: number } = $props();

  let now = $state(Date.now());
  let openStops = $state<Record<string, boolean>>({});
  let openWalk = $state<Record<string, boolean>>({});
  let infos = $state<Record<string, live.BoardingInfo>>({});

  const journey = $derived(app.journeys[index] ?? null);
  const legs = $derived(journey ? meaningfulLegs(journey) : []);
  const leaveIn = $derived(journey ? (journey.departure - now) / 1000 : 0);

  $effect(() => {
    if (journey) mapController.showJourneys(app.journeys, index);
  });

  onMount(() => {
    if (!journey) {
      app.navigate({ name: app.journeys.length ? 'results' : 'home' }, { replace: true });
      return;
    }
    const tick = setInterval(() => { now = Date.now(); }, 15_000);
    loadPlatforms();
    return () => clearInterval(tick);
  });

  /** La voie des RER et des trains, et la direction du quai, pour chaque ligne du trajet. */
  async function loadPlatforms() {
    if (!journey || !app.service.live) return;
    for (const leg of transitLegs(journey)) {
      const stop = boardingStop(leg);
      if (!stop || !leg.line?.id || leg.departure - Date.now() > 2 * 3_600_000) continue;
      try {
        const passages = await app.service.departures(stop.id, leg.line.id, 8);
        const info = live.boardingInfo(leg, passages);
        if (info) infos = { ...infos, [leg.id]: info };
      } catch {
        // Sans temps réel : la direction suffit.
      }
    }
  }

  const walkLength = (leg: Leg) => {
    const cum = geo.cumulative(leg.path);
    return cum.at(-1) ?? 0;
  };

  const delayOf = (planned: number | null, actual: number) => (planned === null ? 0 : Math.round((actual - planned) / 60_000));

  function start() {
    if (!journey) return;
    guidance.start(journey, { demo: app.demo });
    app.navigate({ name: 'guidance' });
  }
</script>

{#if journey}
  <div class="detail">
    <header>
      <button class="icon-button" onclick={() => app.back({ name: 'results' })} aria-label="Retour"><Icon name="back" /></button>
      <div class="summary">
        <p class="eyebrow">{F.transfers(journey.transfers, transitLegs(journey).length > 0)}{journey.fareCents !== null ? ` · ${F.fare(journey.fareCents)}` : ''}</p>
        <p class="headline"><span class="display">{F.duration(duration(journey))}</span><span class="arrive">arrivée {F.time(journey.arrival)}</span></p>
      </div>
    </header>

    <button class="primary go" onclick={start}>
      <Icon name="navigate" size={18} />
      {leaveIn > 60 ? `Démarrer le guidage · départ dans ${F.minutes(leaveIn)} min` : 'Démarrer le guidage'}
    </button>

    <ol class="timeline">
      <li class="endpoint">
        <span class="time">{F.time(journey.departure)}</span>
        <span class="rail"><span class="node start"></span></span>
        <span class="content"><strong>{app.search.from?.name ?? origin(journey)?.name ?? 'Départ'}</strong></span>
      </li>

      {#each legs as leg, i (leg.id)}
        {#if leg.kind === 'transit' && leg.line}
          {@const board = boardingStop(leg)}
          {@const alight = alightingStop(leg)}
          {@const info = infos[leg.id] ?? live.boardingInfo(leg)}
          {@const middle = leg.stops.slice(1, -1)}
          {@const late = delayOf(board?.baseDeparture ?? null, leg.departure)}
          <li class="transit" style:--line={`#${leg.line.color}`} in:fly={{ y: 10, duration: 300, delay: i * 50 }}>
            <span class="time">
              {F.time(leg.departure)}
              {#if late > 0}<small class="late">+{late}</small>{/if}
            </span>
            <span class="rail"><span class="bar"></span><span class="node"></span></span>
            <div class="content">
              <strong>{F.shortName(board?.name ?? leg.from?.name)}</strong>
              <div class="line-row">
                <LineBadge line={leg.line} size="md" />
                <span class="direction">Direction <b>{shortDirection(leg.line.direction)}</b></span>
              </div>
              {#if info}
                <p class="platform" class:known={Boolean(info.platform)}>
                  <Icon name={info.platform ? 'flag' : 'info'} size={14} />
                  {live.boardingTitle(info)}{#if live.boardingDetail(info)}<span class="muted"> · {live.boardingDetail(info)}</span>{/if}
                </p>
              {/if}
              {#if leg.realtime}<p class="live-text small"><span class="pulse"></span>Horaires en temps réel</p>{/if}
              <button class="stops-toggle" onclick={() => (openStops = { ...openStops, [leg.id]: !openStops[leg.id] })} aria-expanded={Boolean(openStops[leg.id])}>
                {F.stops(leg.stops.length - 1)} · {F.duration(duration(leg))}
                <span class="caret" class:open={openStops[leg.id]}><Icon name="down" size={14} /></span>
              </button>
              {#if openStops[leg.id] && middle.length}
                <ul class="stops" transition:slide={{ duration: 260 }}>
                  {#each middle as stop (stop.id + stop.arrival)}
                    <li><span class="stop-time">{F.time(stop.arrival)}</span>{F.shortName(stop.name)}</li>
                  {/each}
                </ul>
              {/if}
            </div>
          </li>
          <li class="alight" style:--line={`#${leg.line.color}`}>
            <span class="time">{F.time(leg.arrival)}</span>
            <span class="rail"><span class="node"></span></span>
            <span class="content"><strong>{F.shortName(alight?.name ?? leg.to?.name)}</strong><small class="muted">Descendre</small></span>
          </li>
        {:else if leg.kind === 'walk' || leg.kind === 'transfer'}
          <li class="walk" in:fly={{ y: 10, duration: 300, delay: i * 50 }}>
            <span class="time"></span>
            <span class="rail"><span class="dots"></span></span>
            <div class="content">
              <button class="walk-row" onclick={() => (openWalk = { ...openWalk, [leg.id]: !openWalk[leg.id] })} disabled={!leg.instructions.length}>
                <Icon name="walk" size={17} />
                <span>{leg.kind === 'transfer' ? 'Correspondance' : 'Marche'} · {F.duration(duration(leg))}{walkLength(leg) > 30 ? ` · ${F.distance(walkLength(leg))}` : ''}</span>
                {#if leg.instructions.length}<span class="caret" class:open={openWalk[leg.id]}><Icon name="down" size={14} /></span>{/if}
              </button>
              {#if openWalk[leg.id]}
                <ol class="instructions" transition:slide={{ duration: 260 }}>
                  {#each leg.instructions as text, k (k)}<li>{text}</li>{/each}
                </ol>
              {/if}
            </div>
          </li>
        {:else if leg.kind === 'wait'}
          <li class="wait">
            <span class="time"></span>
            <span class="rail"><span class="dots"></span></span>
            <span class="content muted"><Icon name="clock" size={15} /> Attente · {F.duration(duration(leg))}</span>
          </li>
        {/if}
      {/each}

      <li class="endpoint">
        <span class="time">{F.time(journey.arrival)}</span>
        <span class="rail"><span class="node end"></span></span>
        <span class="content"><strong>{app.search.to?.name ?? destination(journey)?.name ?? 'Arrivée'}</strong></span>
      </li>
    </ol>
  </div>
{/if}

<style>
  .detail {
    display: flex;
    flex-direction: column;
    gap: 14px;
    padding: 0 16px;
  }

  header {
    display: flex;
    align-items: center;
    gap: 12px;
    padding-top: 4px;
  }

  .summary {
    flex: 1;
  }

  .headline {
    display: flex;
    align-items: baseline;
    gap: 10px;
  }

  .headline .display {
    font-size: 34px;
  }

  .arrive {
    color: var(--secondary);
    font-weight: 600;
  }

  .timeline {
    list-style: none;
    margin: 0;
    padding: 0 0 8px;
  }

  .timeline > li {
    display: grid;
    grid-template-columns: 52px 22px 1fr;
    gap: 0 10px;
    align-items: start;
  }

  .time {
    padding-top: 2px;
    font-weight: 700;
    font-size: 14px;
    font-variant-numeric: tabular-nums;
    text-align: right;
    display: flex;
    flex-direction: column;
    align-items: flex-end;
  }

  .late {
    color: var(--warning);
    font-size: 12px;
  }

  .rail {
    position: relative;
    align-self: stretch;
    display: flex;
    justify-content: center;
    min-height: 34px;
  }

  .node {
    position: relative;
    z-index: 1;
    margin-top: 5px;
    width: 14px;
    height: 14px;
    border-radius: 50%;
    background: var(--bg);
    border: 3px solid var(--line, var(--text));
  }

  .node.start {
    border-color: var(--position);
  }

  .node.end {
    background: var(--text);
    border-color: var(--text);
    border-radius: 4px;
  }

  .bar {
    position: absolute;
    top: 8px;
    bottom: -14px;
    width: 6px;
    border-radius: 3px;
    background: var(--line);
    box-shadow: 0 0 14px color-mix(in srgb, var(--line) 40%, transparent);
  }

  .dots {
    position: absolute;
    top: -4px;
    bottom: -4px;
    border-left: 3px dotted var(--walk);
  }

  .content {
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding-bottom: 16px;
    min-width: 0;
  }

  .content strong {
    font-size: 16px;
  }

  .line-row {
    display: flex;
    align-items: center;
    gap: 10px;
  }

  .direction {
    color: var(--secondary);
  }

  .direction b {
    color: var(--text);
  }

  .platform {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    align-self: flex-start;
    padding: 5px 10px;
    border-radius: 10px;
    background: var(--surface);
    color: var(--secondary);
    font-size: 13px;
    font-weight: 600;
  }

  .platform.known {
    background: var(--live-bg);
    color: var(--live);
  }

  .small {
    font-size: 12px;
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }

  .pulse {
    width: 6px;
    height: 6px;
    border-radius: 50%;
    background: var(--live);
    animation: live-dot 1.6s ease-in-out infinite;
  }

  .stops-toggle,
  .walk-row {
    display: inline-flex;
    align-items: center;
    gap: 8px;
    align-self: flex-start;
    color: var(--muted);
    font-size: 13px;
    font-weight: 600;
  }

  .walk-row {
    color: var(--secondary);
    font-size: 14px;
    padding: 6px 0;
  }

  .walk-row:disabled {
    cursor: default;
  }

  .caret {
    display: grid;
    transition: transform 0.3s var(--spring);
  }

  .caret.open {
    transform: rotate(180deg);
  }

  .stops,
  .instructions {
    margin: 0;
    padding: 0;
    list-style: none;
    display: flex;
    flex-direction: column;
    gap: 6px;
    font-size: 14px;
    color: var(--secondary);
  }

  .instructions {
    list-style: decimal;
    padding-left: 18px;
    color: var(--muted);
  }

  .stop-time {
    display: inline-block;
    width: 44px;
    color: var(--faint);
    font-variant-numeric: tabular-nums;
  }

  .alight .content small {
    font-size: 12px;
  }

  .wait .content {
    flex-direction: row;
    align-items: center;
    gap: 6px;
    font-size: 13px;
    padding-top: 6px;
  }
</style>
