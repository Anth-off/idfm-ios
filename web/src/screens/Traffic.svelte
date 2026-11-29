<script lang="ts">
  import { onMount } from 'svelte';
  import { fly, slide } from 'svelte/transition';
  import { app } from '../lib/app.svelte.ts';
  import { ApiError } from '../lib/api.ts';
  import * as F from '../lib/format.ts';
  import type { LineStatus, Mode } from '../lib/types.ts';
  import Icon from '../components/Icon.svelte';
  import LineBadge from '../components/LineBadge.svelte';
  import { mapController } from '../map/controller.ts';

  let statuses = $state<LineStatus[] | null>(null);
  let failure = $state<string | null>(null);
  let open = $state<string | null>(null);
  let updated = $state(0);

  const sections: { mode: Mode; title: string }[] = [
    { mode: 'metro', title: 'Métro' },
    { mode: 'rer', title: 'RER' },
    { mode: 'train', title: 'Transilien' },
    { mode: 'tram', title: 'Tramway' },
  ];

  const disrupted = $derived((statuses ?? []).filter((s) => s.level !== 'normal'));
  const key = (s: LineStatus) => `${s.line.mode}-${s.line.id ?? s.line.code}`;

  async function load() {
    try {
      statuses = await app.service.traffic();
      failure = null;
      updated = Date.now();
    } catch (error) {
      failure = error instanceof ApiError ? error.message : 'Info trafic indisponible pour le moment.';
      statuses = statuses ?? [];
    }
  }

  onMount(() => {
    mapController.clearRoute();
    mapController.showPlace(null);
    load();
    const refresh = setInterval(() => { if (document.visibilityState === 'visible') load(); }, 120_000);
    return () => clearInterval(refresh);
  });
</script>

<div class="traffic">
  <header>
    <button class="icon-button" onclick={() => app.back()} aria-label="Retour"><Icon name="back" /></button>
    <div class="title">
      <p class="eyebrow">Info trafic{updated ? ` · ${F.time(updated)}` : ''}</p>
      <h2 class="display">{statuses === null ? 'Chargement…' : disrupted.length ? `${disrupted.length} ligne${disrupted.length > 1 ? 's' : ''} perturbée${disrupted.length > 1 ? 's' : ''}` : 'Trafic normal'}</h2>
    </div>
  </header>

  {#if failure && !statuses?.length}
    <div class="empty card"><Icon name="info" size={22} /><p>{failure}</p></div>
  {/if}

  {#if disrupted.length}
    <section class="alerts">
      {#each disrupted as status, i (key(status))}
        <article class="alert card {status.level}" in:fly={{ y: 10, duration: 300, delay: i * 50 }}>
          <div class="alert-head">
            <LineBadge line={status.line} size="md" />
            <strong>{status.level === 'blocked' ? 'Trafic interrompu' : 'Trafic perturbé'}</strong>
          </div>
          {#each status.messages as message (message)}<p>{message}</p>{/each}
        </article>
      {/each}
    </section>
  {/if}

  {#each sections as section (section.mode)}
    {@const list = (statuses ?? []).filter((s) => s.line.mode === section.mode)}
    {#if list.length}
      <section>
        <p class="eyebrow section-title">{section.title}</p>
        <div class="grid">
          {#each list as status (key(status))}
            <button
              class="line {status.level}"
              onclick={() => (open = open === key(status) ? null : key(status))}
              aria-expanded={open === key(status)}
              aria-label={`${status.line.name} : ${status.level === 'normal' ? 'trafic normal' : status.level === 'blocked' ? 'trafic interrompu' : 'trafic perturbé'}`}
            >
              <LineBadge line={status.line} size="md" />
              <span class="state">
                {#if status.level === 'normal'}<Icon name="check" size={14} stroke={2.6} />{:else if status.level === 'blocked'}<Icon name="blocked" size={14} stroke={2.6} />{:else}<Icon name="warning" size={14} stroke={2.4} />{/if}
              </span>
            </button>
          {/each}
        </div>
        {#each list as status (key(status))}
          {#if open === key(status)}
            <div class="detail card" transition:slide={{ duration: 240 }}>
              <strong>{status.line.name}</strong>
              {#if status.messages.length}
                {#each status.messages as message (message)}<p>{message}</p>{/each}
              {:else}
                <p class="muted">Pas de perturbation annoncée.</p>
              {/if}
            </div>
          {/if}
        {/each}
      </section>
    {/if}
  {/each}

  <p class="note faint">Seules les perturbations en cours sur toute la ligne sont affichées (pas les ascenseurs ni les travaux à venir).</p>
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

  .alerts {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }

  .alert {
    display: flex;
    flex-direction: column;
    gap: 8px;
    border-left: 4px solid var(--warning);
  }

  .alert.blocked {
    border-left-color: var(--blocked);
  }

  .alert p {
    color: var(--secondary);
    font-size: 14px;
  }

  .alert-head {
    display: flex;
    align-items: center;
    gap: 10px;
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

  .disrupted .state {
    background: var(--warning-bg);
    color: var(--warning);
  }

  .blocked .state {
    background: var(--blocked-bg);
    color: var(--blocked);
  }

  .disrupted {
    background: #201c16;
  }

  .blocked {
    background: #221618;
  }

  .detail {
    margin-top: 8px;
    display: flex;
    flex-direction: column;
    gap: 6px;
    font-size: 14px;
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
