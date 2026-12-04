<script lang="ts">
  import { onMount } from 'svelte';
  import { fade, fly } from 'svelte/transition';
  import { app } from './lib/app.svelte.ts';
  import { guidance } from './lib/guidance.svelte.ts';
  import { mapController } from './map/controller.ts';
  import Sheet, { type Snap } from './components/Sheet.svelte';
  import Home from './screens/Home.svelte';
  import Results from './screens/Results.svelte';
  import Detail from './screens/Detail.svelte';
  import Guidance from './screens/Guidance.svelte';
  import StopBoard from './screens/StopBoard.svelte';
  import Traffic from './screens/Traffic.svelte';
  import LineTraffic from './screens/LineTraffic.svelte';
  import Settings from './screens/Settings.svelte';

  let snap = $state<Snap>('half');
  let sheet: Sheet | undefined = $state();
  const route = $derived(app.route);
  const screenKey = $derived(JSON.stringify(route));

  // Hauteur du panneau selon l'écran : la carte reste visible pour les itinéraires et le détail.
  $effect(() => {
    const name = route.name;
    snap = name === 'home' || name === 'settings' || name === 'traffic' || name === 'line' || name === 'stop' ? 'full' : 'half';
    sheet?.scrollTop();
  });

  onMount(() => {
    const onPop = () => app.syncFromLocation();
    window.addEventListener('popstate', onPop);
    // Un trajet en cours (page rechargée, onglet rouvert) reprend tout seul.
    app.loadConfig().then(() => {
      if (!guidance.active && guidance.resume() && app.route.name === 'home') app.navigate({ name: 'guidance' });
    });
    if ('serviceWorker' in navigator && import.meta.env.PROD) {
      navigator.serviceWorker.register('/sw.js').catch(() => undefined);
    }
    return () => window.removeEventListener('popstate', onPop);
  });

  function layout({ bottom, left }: { bottom: number; left: number }) {
    mapController.setPadding({ top: 20, bottom: bottom + 12, left: left + 12, right: 20 });
  }
</script>

{#await import('./map/MapView.svelte') then { default: MapView }}
  <MapView />
{/await}

{#if app.serverLive === null}
  <!-- Le temps de savoir si le serveur a les données en direct (ou s'il faut passer en démo). -->
  <div class="splash" out:fade={{ duration: 200 }}><div class="logo"></div></div>
{:else if route.name === 'guidance'}
  <Guidance />
{:else}
  <Sheet bind:this={sheet} bind:snap onlayout={layout} label="Mon Réseau IDF">
    {#key screenKey}
      <div class="screen" in:fly={{ y: 14, duration: 320, delay: 60 }} out:fade={{ duration: 80 }}>
        {#if route.name === 'home'}
          <Home />
        {:else if route.name === 'results'}
          <Results />
        {:else if route.name === 'detail'}
          <Detail index={route.index} />
        {:else if route.name === 'stop'}
          <StopBoard id={route.id} label={route.label} />
        {:else if route.name === 'traffic'}
          <Traffic />
        {:else if route.name === 'line'}
          <LineTraffic id={route.id} code={route.code} mode={route.mode} />
        {:else if route.name === 'settings'}
          <Settings />
        {/if}
      </div>
    {/key}
  </Sheet>
{/if}

{#if app.toast}
  <div class="toast" role="status" transition:fly={{ y: 20, duration: 260 }}>{app.toast}</div>
{/if}

<style>
  .splash {
    position: fixed;
    inset: 0;
    z-index: 30;
    display: grid;
    place-items: center;
    background: var(--bg);
  }

  .splash .logo {
    width: 84px;
    height: 84px;
    border-radius: 22px;
    background: url('/icons/icon-192.png') center / cover;
    box-shadow: 0 10px 40px rgba(0, 0, 0, 0.5);
    animation: breathe 1.4s ease-in-out infinite;
  }

  @keyframes breathe {
    50% {
      transform: scale(0.94);
      opacity: 0.8;
    }
  }

  .screen {
    padding-top: 2px;
  }

  .toast {
    position: fixed;
    z-index: 60;
    left: 50%;
    bottom: calc(24px + var(--safe-bottom));
    transform: translateX(-50%);
    max-width: min(92vw, 420px);
    padding: 12px 16px;
    border-radius: 16px;
    background: var(--raised);
    color: var(--text);
    font-size: 14px;
    font-weight: 600;
    box-shadow: 0 12px 30px rgba(0, 0, 0, 0.5);
  }
</style>
