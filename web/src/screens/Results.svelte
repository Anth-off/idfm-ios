<script lang="ts">
  import { onMount } from 'svelte';
  import { fly, fade } from 'svelte/transition';
  import { app } from '../lib/app.svelte.ts';
  import * as F from '../lib/format.ts';
  import Icon from '../components/Icon.svelte';
  import JourneyCard from '../components/JourneyCard.svelte';
  import { mapController } from '../map/controller.ts';

  let now = $state(Date.now());

  const fromName = $derived(app.search.from?.name ?? 'Ma position');
  const toName = $derived(app.search.to?.name ?? '');
  const when = $derived(
    app.search.at === null
      ? 'Départ maintenant'
      : `${app.search.mode === 'arrival' ? 'Arrivée' : 'Départ'} ${F.day(app.search.at, now)} à ${F.time(app.search.at)}`,
  );
  // Les itinéraires d'avant qui sont déjà partis restent visibles, mais en bas de la liste.
  const stale = $derived(app.searchedAt > 0 && now - app.searchedAt > 10 * 60_000);

  $effect(() => {
    mapController.showPlace(null);
    if (app.journeys.length) mapController.showJourneys(app.journeys, app.selected);
    else mapController.clearRoute();
  });

  onMount(() => {
    if (!app.journeys.length && !app.loading && app.search.to) app.findJourneys();
    if (!app.search.to && !app.journeys.length) app.navigate({ name: 'home' }, { replace: true });
    const tick = setInterval(() => { now = Date.now(); }, 15_000);
    return () => clearInterval(tick);
  });

  function open(index: number) {
    app.selected = index;
    app.navigate({ name: 'detail', index });
  }
</script>

<div class="results">
  <header>
    <button class="icon-button" onclick={() => app.back()} aria-label="Retour"><Icon name="back" /></button>
    <div class="route">
      <p class="from muted">De {fromName} · {when}{app.search.wheelchair ? ' · sans escaliers' : ''}</p>
      <p class="to display">{toName}</p>
    </div>
    <button class="icon-button" onclick={() => app.findJourneys()} aria-label="Actualiser" disabled={app.loading}>
      <span class="spin" class:on={app.loading}><Icon name="refresh" size={18} /></span>
    </button>
  </header>

  {#if stale && !app.loading && app.journeys.length}
    <button class="stale" onclick={() => app.findJourneys()} transition:fade>
      <Icon name="refresh" size={15} /> Horaires d'il y a {F.minutes((now - app.searchedAt) / 1000)} min : actualiser
    </button>
  {/if}

  <div class="list">
    {#if app.loading}
      {#each [0, 1, 2] as i (i)}
        <div class="skeleton placeholder" style:animation-delay={`${i * 120}ms`}></div>
      {/each}
    {:else if app.error}
      <div class="empty card" in:fly={{ y: 12, duration: 300 }}>
        <Icon name="info" size={22} />
        <p>{app.error}</p>
        <button class="chip" onclick={() => app.findJourneys()}><Icon name="refresh" size={15} /> Réessayer</button>
      </div>
    {:else}
      {#each app.journeys as journey, i (journey.id)}
        <div in:fly={{ y: 18, duration: 420, delay: i * 70 }}>
          <JourneyCard {journey} {now} recommended={i === 0} selected={i === app.selected} onclick={() => open(i)} />
        </div>
      {/each}
    {/if}
  </div>
</div>

<style>
  .results {
    display: flex;
    flex-direction: column;
    gap: 12px;
    padding: 0 16px;
  }

  header {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 4px 0 2px;
  }

  .route {
    flex: 1;
    min-width: 0;
  }

  .from {
    font-size: 13px;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }

  .to {
    font-size: 24px;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }

  .spin {
    display: grid;
  }

  .spin.on {
    animation: rotate 0.9s linear infinite;
  }

  @keyframes rotate {
    to {
      transform: rotate(360deg);
    }
  }

  .stale {
    display: flex;
    align-items: center;
    gap: 8px;
    padding: 10px 14px;
    border-radius: 14px;
    background: var(--warning-bg);
    color: var(--warning-text);
    font-size: 13px;
    font-weight: 600;
  }

  .list {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }

  .placeholder {
    height: 168px;
  }

  .empty {
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 12px;
    text-align: center;
    color: var(--secondary);
    padding: 28px 20px;
  }
</style>
