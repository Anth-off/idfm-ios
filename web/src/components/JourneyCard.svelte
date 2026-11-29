<script lang="ts">
  import * as F from '../lib/format.ts';
  import { duration, meaningfulLegs, transitLegs, type Journey } from '../lib/types.ts';
  import Icon from './Icon.svelte';
  import LineBadge from './LineBadge.svelte';

  let { journey, now, recommended = false, selected = false, onclick }: {
    journey: Journey; now: number; recommended?: boolean; selected?: boolean; onclick?: () => void;
  } = $props();

  const legs = $derived(meaningfulLegs(journey).filter((l) => l.kind !== 'wait'));
  const transit = $derived(transitLegs(journey));
  const firstTransit = $derived(transit[0] ?? null);
  const leaveIn = $derived((journey.departure - now) / 1000);
  const live = $derived(transit.some((l) => l.realtime));
  // L'effet le plus grave des perturbations sur ce trajet (même règle que l'état des lignes).
  const disruption = $derived(
    journey.status === 'NO_SERVICE' ? 'blocked'
      : journey.status && !['UNKNOWN_EFFECT', 'OTHER_EFFECT', 'ADDITIONAL_SERVICE'].includes(journey.status) ? 'disrupted' : null,
  );
  const walkingMinutes = $derived(F.minutes(journey.walking));
</script>

<button class="journey card" class:selected {onclick}>
  <div class="top">
    <div class="duration">
      <span class="display big">{F.duration(duration(journey)).replace(' min', '')}</span>
      {#if duration(journey) < 3600}<span class="unit">min</span>{/if}
    </div>
    <div class="times">
      <span class="range">{F.time(journey.departure)} <Icon name="chevron" size={12} stroke={2.6} /> {F.time(journey.arrival)}</span>
      {#if leaveIn > -60 && leaveIn < 3600}
        <span class="leave" class:soon={leaveIn < 300}>
          {leaveIn < 45 ? 'Partez maintenant' : `Partez dans ${F.minutes(leaveIn)} min`}
        </span>
      {:else}
        <span class="leave muted">{F.day(journey.departure, now)}</span>
      {/if}
    </div>
  </div>

  <div class="chain">
    {#each legs as leg, i (leg.id)}
      {#if i > 0}<span class="sep"><Icon name="chevron" size={12} stroke={2.4} /></span>{/if}
      {#if leg.kind === 'transit' && leg.line}
        <LineBadge line={leg.line} size="md" />
      {:else if leg.kind === 'walk' || leg.kind === 'transfer'}
        <span class="walk"><Icon name="walk" size={16} />{F.minutes(duration(leg))}</span>
      {/if}
    {/each}
  </div>

  <div class="meta">
    {#if recommended}<span class="tag">Recommandé</span>{/if}
    {#if live}<span class="tag live"><span class="pulse"></span>Temps réel</span>{/if}
    {#if disruption}<span class="tag warn" class:blocked={disruption === 'blocked'}><Icon name="warning" size={13} />{disruption === 'blocked' ? 'Interrompu' : 'Perturbé'}</span>{/if}
    <span class="muted">{F.transfers(journey.transfers, transit.length > 0)}</span>
    {#if walkingMinutes > 0}<span class="muted">· {walkingMinutes} min à pied</span>{/if}
    {#if journey.fareCents !== null}<span class="muted">· {F.fare(journey.fareCents)}</span>{/if}
  </div>

  {#if firstTransit?.line && leaveIn > -60}
    <div class="first">
      <span class="muted">Départ</span>
      <strong>{F.time(firstTransit.departure)}</strong>
      <span class="muted">de {F.shortName(firstTransit.stops[0]?.name ?? '')}</span>
    </div>
  {/if}
</button>

<style>
  .journey {
    display: flex;
    flex-direction: column;
    gap: 12px;
    width: 100%;
    text-align: left;
    border: 1px solid transparent;
    transition: transform 0.3s var(--spring), border-color 0.2s, background 0.2s;
  }

  .journey:hover {
    background: #1a1f28;
  }

  .journey:active {
    transform: scale(0.985);
  }

  .journey.selected {
    border-color: var(--stroke);
  }

  .top {
    display: flex;
    align-items: flex-end;
    justify-content: space-between;
    gap: 12px;
  }

  .duration {
    display: flex;
    align-items: baseline;
    gap: 4px;
  }

  .big {
    font-size: 40px;
  }

  .unit {
    font-family: var(--display);
    font-weight: 700;
    font-size: 18px;
    color: var(--secondary);
  }

  .times {
    display: flex;
    flex-direction: column;
    align-items: flex-end;
    gap: 2px;
  }

  .range {
    display: inline-flex;
    align-items: center;
    gap: 4px;
    font-weight: 700;
    font-size: 16px;
    font-variant-numeric: tabular-nums;
  }

  .leave {
    font-size: 13px;
    font-weight: 600;
    color: var(--secondary);
  }

  .leave.soon {
    color: var(--live);
  }

  .chain {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px;
  }

  .sep {
    color: var(--faint);
  }

  .walk {
    display: inline-flex;
    align-items: center;
    gap: 2px;
    color: var(--muted);
    font-weight: 600;
    font-size: 13px;
  }

  .meta {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px;
    font-size: 13px;
  }

  .tag {
    display: inline-flex;
    align-items: center;
    gap: 5px;
    padding: 3px 8px;
    border-radius: 8px;
    background: var(--chip);
    font-size: 11px;
    font-weight: 700;
    letter-spacing: 0.06em;
    text-transform: uppercase;
    color: var(--secondary);
  }

  .tag.live {
    background: var(--live-bg);
    color: var(--live);
  }

  .tag.warn {
    background: var(--warning-bg);
    color: var(--warning);
  }

  .tag.warn.blocked {
    background: var(--blocked-bg);
    color: var(--blocked);
  }

  .pulse {
    width: 6px;
    height: 6px;
    border-radius: 50%;
    background: var(--live);
    animation: live-dot 1.6s ease-in-out infinite;
  }

  .first {
    display: flex;
    gap: 6px;
    align-items: baseline;
    padding-top: 10px;
    border-top: 1px solid var(--divider);
    font-size: 13px;
  }

  .first strong {
    font-variant-numeric: tabular-nums;
  }
</style>
