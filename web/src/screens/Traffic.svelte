<script lang="ts">
  import { onMount } from 'svelte';
  import { fly } from 'svelte/transition';
  import { app } from '../lib/app.svelte.ts';
  import { traffic } from '../lib/traffic-state.svelte.ts';
  import * as F from '../lib/format.ts';
  import * as T from '../lib/traffic.ts';
  import type { Line, LineStatus, Mode } from '../lib/types.ts';
  import Icon from '../components/Icon.svelte';
  import LineBadge from '../components/LineBadge.svelte';
  import { mapController } from '../map/controller.ts';

  // L'onglet Trafic : les interruptions et incidents du moment, chaque ligne de métro, RER, train et tram, puis les
  // bus touchés en ce moment ; une recherche pour toute autre ligne. Chaque ligne ouvre sa page (en cours, à venir).
  let query = $state('');
  let now = $state(Date.now());

  const sections: { mode: Mode; title: string }[] = [
    { mode: 'metro', title: 'Métro' },
    { mode: 'rer', title: 'RER' },
    { mode: 'train', title: 'Transilien' },
    { mode: 'tram', title: 'Tramway' },
  ];

  const statuses = $derived(traffic.statuses);
  const feed = $derived(traffic.feed);
  const searching = $derived(query.trim().length > 0);
  const results = $derived(searching ? T.searchLines(statuses ?? [], feed, query) : []);
  // En tête : les lignes interrompues ou perturbées (l'info trafic d'abord, l'état officiel sinon), et les incidents du
  // jour. Des arrêts fermés seulement (une gare en travaux pour des mois) : la ligne reste dans sa grille, en orange.
  const alerts = $derived((statuses ?? []).filter((s) => T.levelOf(s.line, s, feed) !== 'normal' || isNews(s.line)));
  const buses = $derived(feed ? T.current(feed, ['bus', 'cable', 'other'], now).slice(0, 40) : []);
  const perturbed = $derived(T.perturbed(statuses ?? [], feed).length);

  function isNews(line: Line) {
    const found = T.lineFor(feed, line);
    return found !== null && T.isNews(found, now);
  }

  const statusOf = (line: Line) => (statuses ?? []).find((s) => T.sameLine(s.line, line)) ?? null;
  const key = (line: Line) => `${line.mode}-${line.id ?? line.code}`;

  function open(line: Line) {
    app.navigate({ name: 'line', id: line.id ?? T.lineFor(feed, line)?.id ?? null, code: line.code, mode: line.mode });
  }

  onMount(() => {
    mapController.clearRoute();
    mapController.showPlace(null);
    traffic.load();
    // Le serveur relit l'info trafic toutes les deux minutes.
    const refresh = setInterval(() => {
      if (document.visibilityState !== 'visible') return;
      now = Date.now();
      traffic.load();
    }, 120_000);
    return () => clearInterval(refresh);
  });
</script>

{#snippet row(line: Line, status: LineStatus | null)}
  {@const info = T.describe(line, status, feed)}
  <button class="row" onclick={() => open(line)}>
    <LineBadge {line} size="md" />
    <span class="text">
      <strong class="headline {info.tone}">{info.headline}</strong>
      {#each info.details as detail}<span class="detail">{detail}</span>{/each}
    </span>
    <span class="go"><Icon name="chevron" size={16} /></span>
  </button>
{/snippet}

<div class="traffic">
  <header>
    <button class="icon-button" onclick={() => app.back()} aria-label="Retour"><Icon name="back" /></button>
    <div class="title">
      <p class="eyebrow">Info trafic{traffic.updated ? ` · ${F.time(traffic.updated)}` : ''}</p>
      <h2 class="display">{statuses === null ? 'Chargement…' : perturbed ? `${perturbed} ligne${perturbed > 1 ? 's' : ''} perturbée${perturbed > 1 ? 's' : ''}` : 'Trafic normal'}</h2>
    </div>
  </header>

  <label class="field">
    <Icon name="search" size={18} />
    <span class="visually-hidden">Chercher une ligne</span>
    <input bind:value={query} placeholder="Une ligne : bus 75, N151, RER B…" autocomplete="off" autocapitalize="characters" spellcheck="false" enterkeyhint="search" />
    {#if query}
      <button class="clear" onclick={() => (query = '')} aria-label="Effacer la recherche"><Icon name="close" size={14} stroke={2.4} /></button>
    {/if}
  </label>

  {#if searching}
    {#if results.length}
      <section class="rows">
        {#each results as line (key(line))}
          {@render row(line, statusOf(line))}
        {/each}
      </section>
    {:else}
      <div class="empty card">
        <p>Aucune perturbation annoncée pour « {query.trim()} ». Une ligne absente de l'info trafic roule normalement.</p>
      </div>
    {/if}
    {#if !feed && !app.demo && statuses !== null}
      <p class="note faint">L'info trafic des bus est indisponible pour le moment : seuls le métro, le RER, les trains et les trams sont cherchés.</p>
    {/if}
  {:else}
    {#if traffic.failure && !statuses?.length}
      <div class="empty card"><Icon name="info" size={22} /><p>{traffic.failure}</p></div>
    {/if}

    {#if alerts.length}
      <section class="rows">
        {#each alerts as status, i (key(status.line))}
          <div in:fly={{ y: 10, duration: 300, delay: i * 50 }}>{@render row(status.line, status)}</div>
        {/each}
      </section>
    {/if}

    {#each sections as section (section.mode)}
      {@const list = (statuses ?? []).filter((s) => s.line.mode === section.mode)}
      {#if list.length}
        <section>
          <p class="eyebrow section-title">{section.title}</p>
          <div class="grid">
            {#each list as status (key(status.line))}
              {@const info = T.describe(status.line, status, feed)}
              <button class="line {info.tone}" onclick={() => open(status.line)} aria-label={`${status.line.name} : ${info.headline}`}>
                <LineBadge line={status.line} size="md" />
                <span class="state">
                  {#if info.tone === 'live'}<Icon name="check" size={14} stroke={2.6} />{:else if info.tone === 'blocked'}<Icon name="blocked" size={14} stroke={2.6} />{:else}<Icon name="warning" size={14} stroke={2.4} />{/if}
                </span>
              </button>
            {/each}
          </div>
        </section>
      {/if}
    {/each}

    {#if buses.length}
      <section>
        <p class="eyebrow section-title">Bus en ce moment</p>
        <div class="rows">
          {#each buses as item (item.id)}
            {@render row(T.asLine(item), null)}
          {/each}
        </div>
        <p class="note faint">Interruptions et incidents du jour. Travaux, déviations et arrêts déplacés : cherchez la ligne pour les voir.</p>
      </section>
    {/if}

    <p class="note faint">Info trafic officielle d'Île-de-France Mobilités, la même que sur les comptes des lignes. Touchez une ligne pour tout voir : en cours, à venir, arrêts fermés.</p>
  {/if}
</div>

<style>
  .traffic {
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

  h2 {
    font-size: 30px;
  }

  .field {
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

  .rows {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }

  .row {
    display: flex;
    align-items: flex-start;
    gap: 12px;
    width: 100%;
    padding: 14px;
    border-radius: var(--radius-card);
    background: var(--surface);
    text-align: left;
    transition: transform 0.25s var(--spring);
  }

  .row:active {
    transform: scale(0.98);
  }

  .text {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 4px;
  }

  .headline {
    font-size: 15px;
  }

  .detail {
    color: var(--secondary);
    font-size: 13px;
    display: -webkit-box;
    -webkit-line-clamp: 3;
    line-clamp: 3;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }

  .go {
    align-self: center;
    color: var(--faint);
  }

  .live {
    color: var(--live);
  }

  .warning {
    color: var(--warning);
  }

  .blocked {
    color: var(--blocked);
  }

  .section-title {
    padding: 4px 2px 8px;
  }

  .grid {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(64px, 1fr));
    gap: 8px;
  }

  .line {
    position: relative;
    display: grid;
    place-items: center;
    height: 58px;
    border-radius: 16px;
    background: var(--surface);
    transition: transform 0.25s var(--spring), background 0.2s;
  }

  .line:active {
    transform: scale(0.94);
  }

  .state {
    position: absolute;
    right: 6px;
    top: 6px;
    display: grid;
    place-items: center;
    width: 18px;
    height: 18px;
    border-radius: 50%;
    background: var(--live-bg);
    color: var(--live);
  }

  .line.warning {
    background: #201c16;
  }

  .line.blocked {
    background: #221618;
  }

  .line.warning .state {
    background: var(--warning-bg);
    color: var(--warning);
  }

  .line.blocked .state {
    background: var(--blocked-bg);
    color: var(--blocked);
  }

  .empty {
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 10px;
    text-align: center;
    color: var(--secondary);
  }

  .note {
    font-size: 12px;
    padding: 4px 2px 8px;
  }
</style>
