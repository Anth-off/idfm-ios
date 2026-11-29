<script lang="ts">
  import { onMount } from 'svelte';
  import { app } from '../lib/app.svelte.ts';
  import * as F from '../lib/format.ts';
  import Icon from '../components/Icon.svelte';
  import PlaceSearch from '../components/PlaceSearch.svelte';
  import { mapController } from '../map/controller.ts';
  import type { Place } from '../lib/types.ts';

  let picking = $state<null | 'home' | 'work'>(null);
  let installPrompt = $state<(Event & { prompt(): Promise<void> }) | null>(null);
  const standalone = typeof matchMedia !== 'undefined' && matchMedia('(display-mode: standalone)').matches;
  const ios = typeof navigator !== 'undefined' && /iPhone|iPad|iPod/.test(navigator.userAgent);

  onMount(() => {
    mapController.clearRoute();
    const handler = (event: Event) => {
      event.preventDefault();
      installPrompt = event as Event & { prompt(): Promise<void> };
    };
    window.addEventListener('beforeinstallprompt', handler);
    return () => window.removeEventListener('beforeinstallprompt', handler);
  });

  function pick(place: Place | null) {
    if (picking && place) app.setFavorite(picking, place);
    picking = null;
  }
</script>

<div class="settings">
  <header>
    <button class="icon-button" onclick={() => app.back()} aria-label="Retour"><Icon name="back" /></button>
    <h2 class="display">Réglages</h2>
  </header>

  <section class="card group">
    <p class="eyebrow">Lieux</p>
    {#each [{ key: 'home', icon: 'home', title: 'Maison' }, { key: 'work', icon: 'work', title: 'Travail' }] as item (item.key)}
      {@const place = app.saved[item.key as 'home' | 'work']}
      <div class="row">
        <span class="glyph"><Icon name={item.icon} size={18} /></span>
        <button class="text" onclick={() => (picking = item.key as 'home' | 'work')}>
          <strong>{item.title}</strong><small>{place ? place.label : 'Choisir une adresse'}</small>
        </button>
        {#if place}<button class="icon-button small" onclick={() => app.setFavorite(item.key as 'home' | 'work', null)} aria-label={`Effacer ${item.title}`}><Icon name="trash" size={15} /></button>{/if}
      </div>
    {/each}
  </section>

  <section class="card group">
    <p class="eyebrow">Guidage</p>
    <label class="row toggle">
      <span class="glyph"><Icon name="speaker" size={18} /></span>
      <span class="text"><strong>Annonces vocales</strong><small>Ligne à prendre, arrêts avant la descente, retards</small></span>
      <input type="checkbox" checked={app.voice} onchange={(e) => app.setVoice(e.currentTarget.checked)} />
      <span class="switch" aria-hidden="true"></span>
    </label>
    <label class="row">
      <span class="glyph"><Icon name="message" size={18} /></span>
      <span class="text"><strong>Votre prénom</strong><small>Signé au bas des messages de partage</small></span>
      <input class="name" type="text" maxlength="40" value={app.sender} oninput={(e) => app.setSender(e.currentTarget.value)} placeholder="Facultatif" autocomplete="given-name" />
    </label>
    <label class="row toggle">
      <span class="glyph"><Icon name="play" size={16} /></span>
      <span class="text"><strong>Mode démo</strong><small>Rejoue un vrai trajet enregistré, en accéléré, pour essayer le guidage</small></span>
      <input type="checkbox" checked={app.demoChosen} onchange={(e) => app.setDemo(e.currentTarget.checked)} disabled={app.serverLive === false} />
      <span class="switch" aria-hidden="true"></span>
    </label>
    {#if app.serverLive === false}<p class="note">Le serveur n'a pas encore d'accès aux données PRIM : le site est en démo.</p>{/if}
  </section>

  {#if !standalone}
    <section class="card group">
      <p class="eyebrow">Sur l'écran d'accueil</p>
      {#if installPrompt}
        <button class="primary" onclick={() => installPrompt?.prompt()}><Icon name="phone" size={17} /> Installer l'app web</button>
      {:else if ios}
        <p class="note">Dans Safari : bouton Partager <Icon name="share" size={14} /> puis « Sur l'écran d'accueil ». L'app s'ouvre alors en plein écran et peut envoyer des alertes pendant le guidage.</p>
      {:else}
        <p class="note">Ajoutez ce site à l'écran d'accueil depuis le menu du navigateur pour l'ouvrir comme une app.</p>
      {/if}
    </section>
  {/if}

  <section class="card group about">
    <p class="eyebrow">À propos</p>
    <p>Mon Réseau IDF, par N0thyTV. Aussi sur iPhone, avec le guidage sous terre, l'écran verrouillé et la Dynamic Island.</p>
    <p class="muted">Données : Île-de-France Mobilités, plateforme PRIM (temps réel). Carte : OpenFreeMap, © OpenStreetMap.</p>
    <p class="links"><a href="/confidentialite">Confidentialité</a> · <a href="/support">Assistance</a></p>
    <p class="faint">Vos lieux et réglages restent dans ce navigateur. Aujourd'hui : {F.day(Date.now(), Date.now())}.</p>
  </section>
</div>

{#if picking}
  <PlaceSearch title={picking === 'home' ? 'Adresse de la maison' : 'Adresse du travail'} onpick={pick} onclose={() => (picking = null)} />
{/if}

<style>
  .settings {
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

  h2 {
    font-size: 30px;
  }

  .group {
    display: flex;
    flex-direction: column;
    gap: 4px;
  }

  .group .eyebrow {
    padding-bottom: 6px;
  }

  .row {
    position: relative;
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 8px 0;
  }

  .glyph {
    display: grid;
    place-items: center;
    width: 36px;
    height: 36px;
    border-radius: 11px;
    background: var(--raised);
    color: var(--secondary);
    flex: none;
  }

  .text {
    flex: 1;
    display: flex;
    flex-direction: column;
    text-align: left;
    min-width: 0;
  }

  .text small {
    color: var(--muted);
    font-size: 13px;
  }

  .icon-button.small {
    width: 34px;
    height: 34px;
  }

  .toggle {
    cursor: pointer;
  }

  .toggle input {
    position: absolute;
    opacity: 0;
    pointer-events: none;
  }

  .switch {
    position: relative;
    width: 50px;
    height: 30px;
    border-radius: 15px;
    background: var(--chip);
    flex: none;
    transition: background 0.25s;
  }

  .switch::after {
    content: '';
    position: absolute;
    top: 3px;
    left: 3px;
    width: 24px;
    height: 24px;
    border-radius: 50%;
    background: #fff;
    box-shadow: 0 2px 6px rgba(0, 0, 0, 0.35);
    transition: transform 0.3s var(--spring);
  }

  .toggle input:checked + .switch {
    background: var(--live);
  }

  .toggle input:checked + .switch::after {
    transform: translateX(20px);
  }

  .toggle input:focus-visible + .switch {
    outline: 2px solid var(--position);
    outline-offset: 2px;
  }

  .toggle input:disabled + .switch {
    opacity: 0.5;
  }

  .name {
    width: 120px;
    min-height: 36px;
    padding: 0 10px;
    border-radius: 10px;
    border: 1px solid var(--stroke);
    background: var(--bg);
  }

  .note {
    font-size: 13px;
    color: var(--muted);
  }

  .about p {
    font-size: 14px;
  }

  .links a {
    color: var(--secondary);
  }
</style>
