<script lang="ts">
  import { onMount } from 'svelte';
  import { app } from '../lib/app.svelte.ts';
  import { ApiError } from '../lib/api.ts';
  import { traffic } from '../lib/traffic-state.svelte.ts';
  import * as F from '../lib/format.ts';
  import * as T from '../lib/traffic.ts';
  import type { Line, Mode } from '../lib/types.ts';
  import Icon from '../components/Icon.svelte';
  import LineBadge from '../components/LineBadge.svelte';
  import { mapController } from '../map/controller.ts';

  // La page d'une ligne : ses perturbations en cours, à venir, et ses informations, d'après l'info trafic officielle
  // d'Île-de-France Mobilités (la même que sur les comptes des lignes), et ce qu'en disent les voyageurs sur X.
  let { id, code, mode }: { id: string | null; code: string; mode: Mode } = $props();

  let detail = $state<T.LineTraffic | null>(null);
  let failure = $state<string | null>(null);
  let loading = $state(true);
  let now = $state(Date.now());
  let expanded = $state<Record<string, boolean>>({});

  const wanted = $derived({ id, code, mode });
  /** L'état officiel de la ligne (métro, RER, train, tram), s'il est connu. */
  const status = $derived((traffic.statuses ?? []).find((s) => T.sameLine(s.line, wanted)) ?? null);
  // Une fois le détail chargé, lui seul fait foi (le résumé peut avoir une minute de retard).
  const feedLine = $derived(detail ? detail.line : T.lineFor(traffic.feed, wanted));
  const line = $derived<Line>(status?.line ?? (feedLine ? T.asLine(feedLine) : {
    id, code, mode, modeName: '', color: '8A93A3', textColor: 'FFFFFF', direction: '', name: T.displayName({ mode, code, modeName: '' }),
  }));

  // Même priorité que l'onglet Trafic : l'info trafic d'abord, l'état officiel s'il est seul à signaler quelque chose.
  const official = $derived(T.officialFirst(status, feedLine));
  const headline = $derived.by(() => {
    if (official) return official.level === 'blocked' ? 'Trafic interrompu' : 'Trafic perturbé';
    if (feedLine && (T.isAffectedNow(feedLine) || feedLine.upcoming > 0)) return T.summary(feedLine);
    return 'Trafic normal';
  });
  const headTone = $derived.by((): T.Tone => {
    if (official) return T.tone(official.level);
    if (feedLine) {
      if (feedLine.level !== 'normal') return feedLine.works ? 'warning' : T.tone(feedLine.level);
      if (feedLine.partial) return 'warning';
      if (feedLine.upcoming > 0) return 'muted';
    }
    return 'live';
  });
  /** Sous le titre : ce qui se passe, d'où vient le titre. */
  const heroDetail = $derived.by(() => {
    if (official) return official.messages[0] ?? null;
    return feedLine?.title && headTone !== 'live' && headTone !== 'muted' ? T.capitalize(feedLine.title) : null;
  });

  const ongoing = $derived(detail ? T.currentOf(detail) : []);
  const upcoming = $derived(detail ? T.upcomingOf(detail) : []);
  const information = $derived(detail ? T.informationOf(detail) : []);
  const hasDetail = $derived(Boolean(detail?.disruptions.length));
  /** Rien d'annoncé : ni perturbation, ni information, ni message officiel. */
  const quiet = $derived(!loading && !failure && !hasDetail && !(status && (status.level !== 'normal' || status.messages.length)));
  const updated = $derived.by(() => {
    const at = detail?.updatedAt ?? traffic.feed?.updatedAt;
    return at ? Date.parse(at) : null;
  });
  const onX = $derived(T.liveSearch(line));

  async function load() {
    const ready = traffic.load();
    let target = id;
    if (!target) {
      await ready;
      target = T.lineFor(traffic.feed, wanted)?.id ?? null;
    }
    // Sans identifiant (ligne inconnue de l'info trafic) ou en démo : l'état officiel seulement.
    if (!target || app.demo) {
      await ready;
      loading = false;
      return;
    }
    try {
      detail = await app.service.lineTraffic(target);
      failure = null;
    } catch (error) {
      failure = error instanceof ApiError ? error.message : 'Le détail de cette ligne est indisponible pour le moment.';
    } finally {
      loading = false;
      now = Date.now();
    }
  }

  function icon(d: T.TrafficDisruption) {
    if (d.cause === 'works') return 'works';
    if (d.cause === 'information' || d.level === 'info') return 'info';
    return T.disruptionLevel(d) === 'blocked' ? 'blocked' : 'warning';
  }

  onMount(() => {
    mapController.clearRoute();
    mapController.showPlace(null);
    load();
    const refresh = setInterval(() => {
      if (document.visibilityState === 'visible') load();
    }, 120_000);
    return () => clearInterval(refresh);
  });
</script>

{#snippet disruption(d: T.TrafficDisruption)}
  {@const level = T.disruptionLevel(d)}
  {@const shade = level === 'normal' ? 'muted' : T.tone(level)}
  {@const period = T.when(d, now)}
  {@const stops = T.stopsText(d)}
  {@const text = T.disruptionText(d)}
  <article class="disruption">
    <div class="d-head">
      <span class="d-icon {shade}"><Icon name={icon(d)} size={16} stroke={2.2} /></span>
      <strong>{T.titleOf(d)}</strong>
    </div>
    {#if period}<p class="when {shade}">{T.capitalize(period)}</p>{/if}
    {#if stops}<p class="stops">{stops}</p>{/if}
    {#if text}
      <p class="message" class:open={expanded[d.id]}>{text}</p>
      {#if text.length > 200}
        <button class="more" onclick={() => (expanded[d.id] = !expanded[d.id])} aria-expanded={Boolean(expanded[d.id])}>
          {expanded[d.id] ? 'Réduire' : 'Lire la suite'}
        </button>
      {/if}
    {/if}
    {#if d.periods.length > 1}
      <ul class="periods">
        {#each d.periods.slice(0, 4) as p (p.begin)}<li>{T.range(p, now)}</li>{/each}
        {#if d.periodCount > 4}<li>et {d.periodCount - 4} autres créneaux</li>{/if}
      </ul>
    {/if}
  </article>
{/snippet}

{#snippet group(title: string, items: T.TrafficDisruption[])}
  {#if items.length}
    <section>
      <p class="eyebrow section-title">{title}</p>
      <div class="list">
        {#each items as d (d.id)}{@render disruption(d)}{/each}
      </div>
    </section>
  {/if}
{/snippet}

<div class="page">
  <header>
    <button class="icon-button" onclick={() => app.back({ name: 'traffic' })} aria-label="Retour"><Icon name="back" /></button>
    <div class="title">
      <p class="eyebrow">Info trafic{updated ? ` · mise à jour ${F.time(updated)}` : ''}</p>
      <h2 class="display">{line.name}</h2>
    </div>
  </header>

  <div class="hero">
    <LineBadge {line} size="xl" />
    <div class="hero-text">
      <strong class="headline {headTone}">{headline}</strong>
      {#if heroDetail}<p class="secondary">{heroDetail}</p>{/if}
    </div>
  </div>

  {#if loading && !detail}
    {#each [0, 1] as i (i)}<div class="skeleton placeholder" style:animation-delay={`${i * 100}ms`}></div>{/each}
  {:else if hasDetail}
    {@render group('En cours', ongoing)}
    {@render group('À venir', upcoming)}
    {@render group('Informations', information)}
  {:else}
    {#if failure}
      <div class="notice"><Icon name="info" size={18} /><p>{failure}</p></div>
    {/if}
    {#if status?.messages.length}
      <section>
        <p class="eyebrow section-title">Message officiel</p>
        <div class="list">
          {#each status.messages as message}<p class="disruption official">{message}</p>{/each}
        </div>
      </section>
    {/if}
  {/if}

  {#if quiet}
    <div class="quiet"><Icon name="check" size={18} stroke={2.6} /><span>Aucune perturbation annoncée sur cette ligne.</span></div>
  {/if}

  {#if onX}
    <a class="action" href={onX} target="_blank" rel="noopener noreferrer">
      <Icon name="message" size={18} />
      <span>Ce qu'en disent les voyageurs sur X</span>
      <Icon name="chevron" size={16} />
    </a>
  {/if}

  <p class="note faint">Info trafic officielle d'Île-de-France Mobilités, la même que sur les comptes des lignes, relue toutes les deux minutes.</p>
</div>

<style>
  .page {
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

  .title {
    min-width: 0;
  }

  h2 {
    font-size: 30px;
    overflow-wrap: anywhere;
  }

  .hero {
    display: flex;
    align-items: center;
    gap: 14px;
    padding: 16px;
    border-radius: var(--radius-card);
    background: var(--surface);
  }

  .hero-text {
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 4px;
  }

  .headline {
    font-size: 17px;
  }

  .secondary {
    color: var(--secondary);
    font-size: 14px;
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

  .muted {
    color: var(--muted);
  }

  .section-title {
    padding: 4px 2px 8px;
  }

  .list {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }

  .disruption {
    display: flex;
    flex-direction: column;
    gap: 6px;
    padding: 14px 16px;
    border-radius: var(--radius-card);
    background: var(--surface);
  }

  .official {
    color: var(--secondary);
    font-size: 14px;
  }

  .d-head {
    display: flex;
    align-items: flex-start;
    gap: 8px;
    font-size: 15px;
  }

  .d-icon {
    flex: none;
    display: grid;
    place-items: center;
    padding-top: 1px;
  }

  .when {
    font-size: 13px;
    font-weight: 600;
  }

  .stops {
    color: var(--secondary);
    font-size: 13px;
  }

  .message {
    color: var(--secondary);
    font-size: 13px;
    white-space: pre-line;
    display: -webkit-box;
    -webkit-line-clamp: 4;
    line-clamp: 4;
    -webkit-box-orient: vertical;
    overflow: hidden;
  }

  .message.open {
    display: block;
  }

  .more {
    align-self: flex-start;
    color: var(--text);
    font-size: 13px;
    font-weight: 600;
    text-decoration: underline;
    text-underline-offset: 3px;
  }

  .periods {
    margin: 0;
    padding: 0;
    list-style: none;
    color: var(--muted);
    font-size: 12px;
    font-variant-numeric: tabular-nums;
  }

  .placeholder {
    height: 92px;
  }

  .notice,
  .quiet {
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 14px 16px;
    border-radius: var(--radius-card);
    background: var(--surface);
    font-size: 14px;
  }

  .notice {
    color: var(--secondary);
  }

  .quiet {
    color: var(--live);
    font-weight: 600;
  }

  .action {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 14px 16px;
    border-radius: var(--radius-card);
    background: var(--surface);
    color: var(--text);
    font-size: 15px;
    font-weight: 600;
    text-decoration: none;
  }

  .action span {
    flex: 1;
  }

  .note {
    font-size: 12px;
    padding: 4px 2px 8px;
  }
</style>
