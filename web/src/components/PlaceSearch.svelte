<script lang="ts">
  import { onMount } from 'svelte';
  import { fly, fade } from 'svelte/transition';
  import { flip } from 'svelte/animate';
  import { app } from '../lib/app.svelte.ts';
  import { ApiError } from '../lib/api.ts';
  import type { Place } from '../lib/types.ts';
  import Icon from './Icon.svelte';

  // Recherche d'un lieu : gare, arrêt, adresse ou lieu public (API « places » de PRIM).
  let {
    title,
    allowPosition = false,
    stopsOnly = false,
    onpick,
    onclose,
  }: { title: string; allowPosition?: boolean; stopsOnly?: boolean; onpick: (place: Place | null) => void; onclose: () => void } = $props();

  let query = $state('');
  let results = $state<Place[]>([]);
  let searching = $state(false);
  let failure = $state<string | null>(null);
  let input: HTMLInputElement | undefined = $state();
  let timer: ReturnType<typeof setTimeout> | null = null;
  let generation = 0;

  const icon = (place: Place) => {
    switch (place.kind) {
      case 'stopArea': case 'stopPoint': return 'station';
      case 'address': return 'pin';
      case 'poi': return 'star';
      case 'position': return 'locate';
      default: return 'pin';
    }
  };

  const kindLabel = (place: Place) => {
    switch (place.kind) {
      case 'stopArea': case 'stopPoint': return 'Gare, station ou arrêt';
      case 'address': return 'Adresse';
      case 'poi': return 'Lieu';
      case 'city': return 'Commune';
      default: return '';
    }
  };

  function search(text: string) {
    if (timer) clearTimeout(timer);
    const trimmed = text.trim();
    if (trimmed.length < 2) {
      results = [];
      searching = false;
      failure = null;
      return;
    }
    searching = true;
    timer = setTimeout(async () => {
      const mine = ++generation;
      try {
        const found = await app.service.places(trimmed, app.position?.point ?? null);
        if (mine !== generation) return;
        // Pour les départs : seulement les gares et stations (le tableau des départs est celui d'une zone d'arrêt).
        results = found.filter((p) => p.lat !== null && p.lon !== null && (!stopsOnly || p.kind === 'stopArea'));
        failure = null;
      } catch (error) {
        if (mine !== generation) return;
        failure = error instanceof ApiError ? error.message : 'Recherche impossible pour le moment.';
      } finally {
        if (mine === generation) searching = false;
      }
    }, 260);
  }

  function pick(place: Place | null) {
    if (place) app.remember(place);
    onpick(place);
  }

  function keydown(event: KeyboardEvent) {
    if (event.key === 'Escape') onclose();
    if (event.key === 'Enter' && results[0]) pick(results[0]);
  }

  onMount(() => {
    requestAnimationFrame(() => input?.focus());
  });

  const recents = $derived(stopsOnly ? app.saved.recents.filter((p) => p.kind === 'stopArea') : app.saved.recents);

  const quick = $derived(
    [
      !stopsOnly && app.saved.home ? { key: 'home', icon: 'home', title: 'Maison', place: app.saved.home } : null,
      !stopsOnly && app.saved.work ? { key: 'work', icon: 'work', title: 'Travail', place: app.saved.work } : null,
    ].filter((x): x is { key: string; icon: string; title: string; place: Place } => Boolean(x)),
  );
</script>

<div class="overlay" transition:fade={{ duration: 160 }}>
  <div class="panel" transition:fly={{ y: 40, duration: 380, opacity: 0 }}>
    <header>
      <button class="icon-button" onclick={onclose} aria-label="Fermer"><Icon name="back" /></button>
      <label class="field">
        <Icon name="search" size={18} />
        <span class="visually-hidden">{title}</span>
        <input
          bind:this={input}
          bind:value={query}
          oninput={() => search(query)}
          onkeydown={keydown}
          placeholder={title}
          autocomplete="off"
          autocapitalize="off"
          spellcheck="false"
          enterkeyhint="search"
        />
        {#if query}
          <button class="clear" onclick={() => { query = ''; search(''); input?.focus(); }} aria-label="Effacer"><Icon name="close" size={16} /></button>
        {/if}
      </label>
    </header>

    <div class="list scroll">
      {#if query.trim().length < 2}
        {#if allowPosition}
          <button class="row" onclick={() => pick(null)}>
            <span class="glyph position"><Icon name="navigate" size={18} /></span>
            <span class="text"><strong>Ma position</strong><small>Partir d'où vous êtes</small></span>
          </button>
        {/if}
        {#each quick as item (item.key)}
          <button class="row" onclick={() => pick(item.place)}>
            <span class="glyph"><Icon name={item.icon} size={18} /></span>
            <span class="text"><strong>{item.title}</strong><small>{item.place.label}</small></span>
          </button>
        {/each}
        {#if recents.length}
          <p class="eyebrow section">Récents</p>
          {#each recents as place (place.id)}
            <div class="row-wrap" animate:flip={{ duration: 250 }}>
              <button class="row" onclick={() => pick(place)}>
                <span class="glyph"><Icon name={icon(place)} size={18} /></span>
                <span class="text"><strong>{place.name}</strong><small>{place.label}</small></span>
              </button>
              <button class="forget" onclick={() => app.forget(place)} aria-label={`Retirer ${place.name} des récents`}><Icon name="close" size={14} /></button>
            </div>
          {/each}
        {:else if !allowPosition && !quick.length}
          <p class="hint">Tapez le nom d'une gare, d'une station, d'une adresse ou d'un lieu.</p>
        {/if}
      {:else if failure}
        <p class="hint warning-text">{failure}</p>
      {:else if searching && !results.length}
        {#each [0, 1, 2, 3] as i (i)}
          <div class="skeleton-row skeleton" style:animation-delay={`${i * 90}ms`}></div>
        {/each}
      {:else if !results.length}
        <p class="hint">Aucun résultat pour « {query.trim()} ».</p>
      {:else}
        {#each results as place, i (place.id)}
          <button class="row" onclick={() => pick(place)} in:fly={{ y: 8, duration: 220, delay: i * 25 }}>
            <span class="glyph"><Icon name={icon(place)} size={18} /></span>
            <span class="text"><strong>{place.name}</strong><small>{kindLabel(place)}{place.label !== place.name ? ` · ${place.label}` : ''}</small></span>
          </button>
        {/each}
      {/if}
    </div>
  </div>
</div>

<style>
  .overlay {
    position: fixed;
    inset: 0;
    z-index: 40;
    background: rgba(8, 10, 14, 0.55);
    backdrop-filter: blur(6px);
    -webkit-backdrop-filter: blur(6px);
  }

  .panel {
    position: absolute;
    inset: 0;
    display: flex;
    flex-direction: column;
    background: var(--bg);
    padding-top: var(--safe-top);
  }

  @media (min-width: 960px) {
    .panel {
      left: 16px;
      top: 16px;
      bottom: 16px;
      width: var(--panel-width);
      border-radius: 26px;
      box-shadow: 0 20px 60px rgba(0, 0, 0, 0.5), 0 0 0 1px var(--divider);
      overflow: hidden;
    }
  }

  header {
    display: flex;
    gap: 10px;
    align-items: center;
    padding: 12px 16px;
    border-bottom: 1px solid var(--divider);
  }

  .field {
    flex: 1;
    display: flex;
    align-items: center;
    gap: 10px;
    height: 46px;
    padding: 0 12px 0 14px;
    border-radius: 16px;
    background: var(--surface);
    border: 1px solid var(--stroke);
    color: var(--muted);
  }

  .field:focus-within {
    border-color: var(--position);
  }

  input {
    flex: 1;
    min-width: 0;
    background: none;
    border: 0;
    outline: none;
    font-size: 16px;
    color: var(--text);
  }

  input::placeholder {
    color: var(--faint);
  }

  .clear {
    display: grid;
    place-items: center;
    width: 26px;
    height: 26px;
    border-radius: 50%;
    background: var(--chip);
  }

  .list {
    flex: 1;
    padding: 8px 8px calc(24px + var(--safe-bottom));
  }

  .section {
    padding: 18px 12px 6px;
  }

  .row-wrap {
    position: relative;
  }

  .row {
    display: flex;
    align-items: center;
    gap: 14px;
    width: 100%;
    padding: 11px 12px;
    border-radius: 16px;
    text-align: left;
    transition: background 0.15s;
  }

  .row:hover,
  .row:active {
    background: var(--surface);
  }

  .row-wrap .row {
    padding-right: 48px;
  }

  .glyph {
    display: grid;
    place-items: center;
    width: 38px;
    height: 38px;
    border-radius: 12px;
    background: var(--surface);
    color: var(--secondary);
    flex: none;
  }

  .glyph.position {
    background: rgba(47, 107, 255, 0.16);
    color: var(--position);
  }

  .text {
    display: flex;
    flex-direction: column;
    min-width: 0;
  }

  .text strong {
    font-weight: 600;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }

  .text small {
    color: var(--muted);
    font-size: 13px;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }

  .forget {
    position: absolute;
    right: 10px;
    top: 50%;
    transform: translateY(-50%);
    display: grid;
    place-items: center;
    width: 30px;
    height: 30px;
    border-radius: 50%;
    color: var(--faint);
  }

  .forget:hover {
    background: var(--chip);
    color: var(--text);
  }

  .hint {
    padding: 24px 16px;
    color: var(--muted);
    text-align: center;
  }

  .skeleton-row {
    height: 56px;
    margin: 6px 4px;
    border-radius: 16px;
  }
</style>
