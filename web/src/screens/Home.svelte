<script lang="ts">
  import { onMount } from 'svelte';
  import { slide, fly } from 'svelte/transition';
  import { app } from '../lib/app.svelte.ts';
  import * as F from '../lib/format.ts';
  import { guidance } from '../lib/guidance.svelte.ts';
  import { traffic as trafficState } from '../lib/traffic-state.svelte.ts';
  import { perturbed } from '../lib/traffic.ts';
  import type { Place } from '../lib/types.ts';
  import Icon from '../components/Icon.svelte';
  import LineBadge from '../components/LineBadge.svelte';
  import PlaceSearch from '../components/PlaceSearch.svelte';
  import { mapController } from '../map/controller.ts';

  let picking = $state<null | 'from' | 'to' | 'home' | 'work' | 'stop'>(null);
  let timeOpen = $state(false);
  let now = $state(Date.now());

  const search = $derived(app.search);
  // Les mêmes lignes perturbées que l'onglet Trafic : l'état officiel, ou l'info trafic de toutes les lignes.
  const traffic = $derived(trafficState.statuses);
  const disrupted = $derived(perturbed(traffic ?? [], trafficState.feed));
  const timeLabel = $derived(
    search.at === null
      ? 'Partir maintenant'
      : `${search.mode === 'arrival' ? 'Arriver' : 'Partir'} ${F.day(search.at, now) === "aujourd'hui" ? '' : `${F.day(search.at, now)} `}à ${F.time(search.at)}`,
  );

  onMount(() => {
    mapController.clearRoute();
    mapController.showPlace(null);
    const tick = setInterval(() => { now = Date.now(); }, 30_000);
    trafficState.load();
    return () => clearInterval(tick);
  });

  function pick(place: Place | null) {
    const field = picking;
    picking = null;
    if (field === 'home' || field === 'work') {
      if (place) app.setFavorite(field, place);
      return;
    }
    if (field === 'stop') {
      if (place) openStop(place);
      return;
    }
    if (field === 'from') app.search = { ...app.search, from: place };
    if (field === 'to') {
      if (!place) return;
      app.search = { ...app.search, to: place };
      go();
    }
  }

  function openStop(place: Place) {
    app.navigate({ name: 'stop', id: place.id, label: place.name });
  }

  function go() {
    if (!app.search.to) {
      picking = 'to';
      return;
    }
    app.findJourneys();
    app.navigate({ name: 'results' });
  }

  function goTo(place: Place | null, which: 'home' | 'work') {
    if (!place) {
      picking = which;
      return;
    }
    app.search = { ...app.search, to: place };
    go();
  }

  function setTime(mode: 'now' | 'departure' | 'arrival') {
    if (mode === 'now') {
      app.search = { ...app.search, at: null, mode: 'departure' };
      timeOpen = false;
      return;
    }
    app.search = { ...app.search, mode, at: app.search.at ?? Date.now() + 15 * 60_000 };
  }

  function setDate(value: string) {
    const at = F.fromLocalInput(value);
    if (at !== null) app.search = { ...app.search, at };
  }
</script>

<div class="home">
  <header class="brand">
    <div class="logo" aria-hidden="true"><span></span></div>
    <div class="titles">
      <h1 class="display">Mon Réseau IDF</h1>
      <p class="muted">Métro, RER, tram, bus et trains d'Île-de-France</p>
    </div>
    <button class="icon-button" onclick={() => app.navigate({ name: 'settings' })} aria-label="Réglages"><Icon name="settings" /></button>
  </header>

  {#if guidance.active}
    <button class="resume" onclick={() => app.navigate({ name: 'guidance' })} in:fly={{ y: -10, duration: 300 }}>
      <span class="live-dot"></span>
      <span class="text"><strong>Guidage en cours</strong><small>{guidance.summary}</small></span>
      <Icon name="chevron" size={18} />
    </button>
  {/if}

  <section class="search card" aria-label="Rechercher un itinéraire">
    <div class="fields">
      <button class="place-field" onclick={() => (picking = 'from')}>
        <span class="marker from"></span>
        <span class="value" class:placeholder={!search.from}>
          {#if search.from}{search.from.name}{:else}<span class="position"><Icon name="navigate" size={14} /> Ma position</span>{/if}
        </span>
      </button>
      <div class="line-between"></div>
      <button class="place-field" onclick={() => (picking = 'to')}>
        <span class="marker to"></span>
        <span class="value" class:placeholder={!search.to}>{search.to?.name ?? 'Où allez-vous ?'}</span>
      </button>
      <button class="swap icon-button" onclick={() => app.swap()} aria-label="Inverser départ et arrivée"><Icon name="swap" size={18} /></button>
    </div>

    <div class="options">
      <button class="chip" class:off={search.at === null} onclick={() => (timeOpen = !timeOpen)} aria-expanded={timeOpen}>
        <Icon name="clock" size={15} /> {timeLabel} <Icon name="down" size={14} />
      </button>
      <button class="chip" class:off={!search.wheelchair} onclick={() => (app.search = { ...app.search, wheelchair: !app.search.wheelchair })} aria-pressed={search.wheelchair}>
        <Icon name="accessible" size={15} /> Sans escaliers
      </button>
    </div>

    {#if timeOpen}
      <div class="time" transition:slide={{ duration: 260 }}>
        <div class="segmented" role="radiogroup" aria-label="Heure">
          <button role="radio" aria-checked={search.at === null} class:on={search.at === null} onclick={() => setTime('now')}>Maintenant</button>
          <button role="radio" aria-checked={search.at !== null && search.mode === 'departure'} class:on={search.at !== null && search.mode === 'departure'} onclick={() => setTime('departure')}>Partir à</button>
          <button role="radio" aria-checked={search.at !== null && search.mode === 'arrival'} class:on={search.at !== null && search.mode === 'arrival'} onclick={() => setTime('arrival')}>Arriver à</button>
        </div>
        {#if search.at !== null}
          <input type="datetime-local" value={F.toLocalInput(search.at)} onchange={(e) => setDate(e.currentTarget.value)} aria-label="Date et heure" />
        {/if}
      </div>
    {/if}

    <button class="primary" onclick={go} disabled={!search.to}>
      <Icon name="search" size={18} stroke={2.4} /> Rechercher
    </button>
  </section>

  <section class="favorites">
    <button class="favorite card" onclick={() => goTo(app.saved.home, 'home')}>
      <span class="glyph"><Icon name="home" size={18} /></span>
      <span class="text"><strong>Maison</strong><small>{app.saved.home ? F.shortName(app.saved.home.name) : 'Ajouter'}</small></span>
    </button>
    <button class="favorite card" onclick={() => goTo(app.saved.work, 'work')}>
      <span class="glyph"><Icon name="work" size={18} /></span>
      <span class="text"><strong>Travail</strong><small>{app.saved.work ? F.shortName(app.saved.work.name) : 'Ajouter'}</small></span>
    </button>
  </section>

  <section class="shortcuts">
    <button class="shortcut card" onclick={() => (picking = 'stop')}>
      <span class="glyph"><Icon name="station" size={20} /></span>
      <span class="text"><strong>Prochains départs</strong><small>Les passages en temps réel d'une gare ou d'un arrêt</small></span>
      <Icon name="chevron" size={18} />
    </button>

    <button class="shortcut card traffic" onclick={() => app.navigate({ name: 'traffic' })}>
      <span class="glyph" class:warn={disrupted.length > 0}><Icon name={disrupted.length ? 'warning' : 'check'} size={20} /></span>
      <span class="text">
        <strong>Info trafic</strong>
        <small>
          {#if traffic === null}Chargement…{:else if !traffic.length}Indisponible pour le moment{:else if disrupted.length}{disrupted.length} ligne{disrupted.length > 1 ? 's' : ''} perturbée{disrupted.length > 1 ? 's' : ''}{:else}Trafic normal sur le métro, le RER et le train{/if}
        </small>
        {#if disrupted.length}
          <span class="badges">
            {#each disrupted.slice(0, 8) as status (status.line.id ?? status.line.code)}
              <LineBadge line={status.line} size="sm" />
            {/each}
          </span>
        {/if}
      </span>
      <Icon name="chevron" size={18} />
    </button>
  </section>

  {#if app.demo}
    <p class="demo-note"><Icon name="info" size={15} /> Démo : un vrai trajet enregistré (Oberkampf → La Défense), recalé sur l'heure actuelle.</p>
  {/if}

  <footer>
    <p>Données temps réel : Île-de-France Mobilités (PRIM)</p>
    <p><a href="/confidentialite">Confidentialité</a> · <a href="/support">Assistance</a> · Développé par N0thyTV</p>
  </footer>
</div>

{#if picking}
  <PlaceSearch
    title={picking === 'from' ? 'Départ' : picking === 'to' ? 'Où allez-vous ?' : picking === 'stop' ? 'Gare, station ou arrêt' : picking === 'home' ? 'Adresse de la maison' : 'Adresse du travail'}
    allowPosition={picking === 'from'}
    stopsOnly={picking === 'stop'}
    onpick={pick}
    onclose={() => (picking = null)}
  />
{/if}

<style>
  .home {
    display: flex;
    flex-direction: column;
    gap: 14px;
    padding: 4px 16px 0;
  }

  .brand {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 6px 0 2px;
  }

  .logo {
    width: 42px;
    height: 42px;
    border-radius: 12px;
    background: url('/icons/icon-192.png') center / cover;
    box-shadow: 0 4px 14px rgba(0, 0, 0, 0.4);
    flex: none;
  }

  .titles {
    flex: 1;
    min-width: 0;
  }

  h1 {
    font-size: 26px;
  }

  .titles p {
    font-size: 13px;
  }

  .resume {
    display: flex;
    align-items: center;
    gap: 12px;
    width: 100%;
    padding: 14px 16px;
    border-radius: var(--radius-card);
    background: var(--live-bg);
    color: var(--live);
    text-align: left;
  }

  .resume .text {
    flex: 1;
    display: flex;
    flex-direction: column;
  }

  .resume small {
    color: var(--secondary);
  }

  .live-dot {
    width: 10px;
    height: 10px;
    border-radius: 50%;
    background: var(--live);
    box-shadow: 0 0 0 4px rgba(61, 220, 151, 0.2);
    animation: live-dot 1.6s ease-in-out infinite;
  }

  .search {
    display: flex;
    flex-direction: column;
    gap: 14px;
  }

  .fields {
    position: relative;
    display: flex;
    flex-direction: column;
    padding-right: 52px;
  }

  .place-field {
    display: flex;
    align-items: center;
    gap: 14px;
    min-height: 48px;
    text-align: left;
    border-radius: 12px;
  }

  .place-field + .line-between + .place-field {
    border-top: 1px solid var(--divider);
  }

  .marker {
    width: 12px;
    height: 12px;
    border-radius: 50%;
    flex: none;
  }

  .marker.from {
    border: 3px solid var(--position);
  }

  .marker.to {
    background: var(--text);
    border-radius: 3px;
  }

  .line-between {
    position: absolute;
    left: 5px;
    top: 34px;
    height: 28px;
    border-left: 2px dotted var(--stroke);
  }

  .value {
    font-size: 17px;
    font-weight: 600;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }

  .value.placeholder {
    color: var(--muted);
    font-weight: 500;
  }

  .position {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    color: var(--position);
    font-weight: 600;
  }

  .swap {
    position: absolute;
    right: 0;
    top: 50%;
    transform: translateY(-50%);
  }

  .swap:active {
    transform: translateY(-50%) rotate(180deg);
  }

  .options {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }

  .time {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }

  .segmented {
    display: grid;
    grid-template-columns: repeat(3, 1fr);
    padding: 3px;
    border-radius: 12px;
    background: var(--bg);
  }

  .segmented button {
    min-height: 34px;
    border-radius: 9px;
    font-size: 13px;
    font-weight: 600;
    color: var(--muted);
    transition: background 0.2s, color 0.2s;
  }

  .segmented button.on {
    background: var(--raised);
    color: var(--text);
  }

  input[type='datetime-local'] {
    min-height: 44px;
    padding: 0 12px;
    border-radius: 12px;
    border: 1px solid var(--stroke);
    background: var(--bg);
    color-scheme: dark;
  }

  .favorites {
    display: grid;
    grid-template-columns: 1fr 1fr;
    gap: 10px;
  }

  .favorite,
  .shortcut {
    display: flex;
    align-items: center;
    gap: 12px;
    text-align: left;
    transition: transform 0.3s var(--spring), background 0.2s;
  }

  .favorite:active,
  .shortcut:active {
    transform: scale(0.97);
  }

  .favorite:hover,
  .shortcut:hover {
    background: #1a1f28;
  }

  .glyph {
    display: grid;
    place-items: center;
    width: 38px;
    height: 38px;
    border-radius: 12px;
    background: var(--raised);
    color: var(--secondary);
    flex: none;
  }

  .glyph.warn {
    background: var(--warning-bg);
    color: var(--warning);
  }

  .traffic .glyph:not(.warn) {
    background: var(--live-bg);
    color: var(--live);
  }

  .text {
    flex: 1;
    display: flex;
    flex-direction: column;
    min-width: 0;
  }

  .text small {
    color: var(--muted);
    font-size: 13px;
    white-space: nowrap;
    overflow: hidden;
    text-overflow: ellipsis;
  }

  .shortcuts {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }

  .badges {
    display: flex;
    flex-wrap: wrap;
    gap: 4px;
    margin-top: 6px;
  }

  .demo-note {
    display: flex;
    gap: 8px;
    align-items: flex-start;
    padding: 12px 14px;
    border-radius: 16px;
    background: var(--warning-bg);
    color: var(--warning-text);
    font-size: 13px;
  }

  footer {
    padding: 10px 4px 8px;
    color: var(--faint);
    font-size: 12px;
    display: flex;
    flex-direction: column;
    gap: 2px;
  }

  footer a {
    color: var(--muted);
  }
</style>
