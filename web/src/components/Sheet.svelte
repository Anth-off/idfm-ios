<script lang="ts" module>
  export type Snap = 'peek' | 'half' | 'full';
</script>

<script lang="ts">
  import { onMount, type Snippet } from 'svelte';

  // Le panneau de l'app : feuille à tirer en bas de l'écran sur téléphone (trois hauteurs), colonne
  // à gauche de la carte sur ordinateur.
  let {
    snap = $bindable<Snap>('half'),
    snaps = ['peek', 'half', 'full'] as Snap[],
    header,
    children,
    onlayout = () => {},
    label = 'Panneau',
    topInset = 12,
  }: {
    snap?: Snap;
    snaps?: Snap[];
    header?: Snippet;
    children: Snippet;
    onlayout?: (layout: { bottom: number; left: number }) => void;
    label?: string;
    /** Espace gardé en haut de l'écran quand la feuille est tout en haut (le bandeau du guidage). */
    topInset?: number;
  } = $props();

  let viewport = $state({ width: 390, height: 844 });
  let dragHeight = $state<number | null>(null);
  let body: HTMLDivElement | undefined = $state();
  const desktop = $derived(viewport.width >= 960);

  function heightFor(s: Snap): number {
    const max = viewport.height - topInset;
    if (s === 'full') return max;
    if (s === 'half') return Math.min(max, Math.max(320, Math.round(viewport.height * 0.56)));
    return Math.min(max, Math.max(200, Math.round(viewport.height * 0.3)));
  }

  const height = $derived(dragHeight ?? heightFor(snap));

  $effect(() => {
    if (desktop) onlayout({ bottom: 0, left: 440 + 16 });
    else onlayout({ bottom: heightFor(snap), left: 0 });
  });

  onMount(() => {
    const update = () => {
      viewport = { width: window.innerWidth, height: window.visualViewport?.height ?? window.innerHeight };
    };
    update();
    window.addEventListener('resize', update);
    window.visualViewport?.addEventListener('resize', update);
    return () => {
      window.removeEventListener('resize', update);
      window.visualViewport?.removeEventListener('resize', update);
    };
  });

  let start: { y: number; height: number; time: number } | null = null;
  let lastMoves: { y: number; time: number }[] = [];

  function down(event: PointerEvent) {
    if (desktop || event.button > 0) return;
    // Un bouton dans l'en-tête reste un bouton.
    if ((event.target as HTMLElement).closest('button, input, a, select, label')) return;
    start = { y: event.clientY, height, time: performance.now() };
    lastMoves = [{ y: event.clientY, time: start.time }];
    (event.currentTarget as HTMLElement).setPointerCapture(event.pointerId);
  }

  function move(event: PointerEvent) {
    if (!start) return;
    const delta = start.y - event.clientY;
    const max = heightFor('full');
    const min = heightFor(snaps[0]) * 0.7;
    let next = start.height + delta;
    // Résistance au-delà des bords.
    if (next > max) next = max + (next - max) * 0.2;
    if (next < min) next = min - (min - next) * 0.2;
    dragHeight = next;
    lastMoves = [...lastMoves.slice(-4), { y: event.clientY, time: performance.now() }];
  }

  function up() {
    if (!start || dragHeight === null) {
      start = null;
      return;
    }
    const first = lastMoves[0];
    const last = lastMoves.at(-1) ?? first;
    const velocity = last && first && last.time > first.time ? (first.y - last.y) / (last.time - first.time) : 0;
    // Un geste vif choisit la hauteur suivante dans son sens, sinon la plus proche.
    const projected = dragHeight + velocity * 220;
    let best = snaps[0];
    for (const s of snaps) if (Math.abs(heightFor(s) - projected) < Math.abs(heightFor(best) - projected)) best = s;
    snap = best;
    dragHeight = null;
    start = null;
  }

  function toggle() {
    const index = snaps.indexOf(snap);
    snap = snaps[(index + 1) % snaps.length];
  }

  /** Remonter le contenu en haut (changement d'écran). */
  export function scrollTop() {
    body?.scrollTo({ top: 0 });
  }
</script>

<section
  class="sheet"
  class:desktop
  class:dragging={dragHeight !== null}
  style:height={desktop ? undefined : `${height}px`}
  aria-label={label}
>
  <!-- svelte-ignore a11y_no_static_element_interactions -->
  <div class="grip" onpointerdown={down} onpointermove={move} onpointerup={up} onpointercancel={up}>
    {#if !desktop}
      <button class="handle" onclick={toggle} aria-label="Agrandir ou réduire le panneau"><span></span></button>
    {/if}
    {#if header}{@render header()}{/if}
  </div>
  <div class="body scroll" bind:this={body}>
    {@render children()}
  </div>
</section>

<style>
  .sheet {
    position: fixed;
    left: 0;
    right: 0;
    bottom: 0;
    z-index: 10;
    display: flex;
    flex-direction: column;
    background: var(--bg);
    border-radius: 26px 26px 0 0;
    box-shadow: 0 -12px 40px rgba(0, 0, 0, 0.45), 0 -1px 0 var(--divider);
    transition: height 0.5s var(--spring);
    will-change: height;
    overflow: hidden;
  }

  .sheet.dragging {
    transition: none;
  }

  .sheet.desktop {
    left: 16px;
    top: 16px;
    bottom: 16px;
    width: var(--panel-width);
    right: auto;
    border-radius: 26px;
    box-shadow: 0 20px 60px rgba(0, 0, 0, 0.5), 0 0 0 1px var(--divider);
  }

  .grip {
    flex: none;
    touch-action: none;
    user-select: none;
  }

  .desktop .grip {
    touch-action: auto;
  }

  .handle {
    display: grid;
    place-items: center;
    width: 100%;
    height: 22px;
    cursor: grab;
  }

  .handle span {
    width: 38px;
    height: 5px;
    border-radius: 3px;
    background: var(--stroke);
  }

  .body {
    flex: 1;
    min-height: 0;
    padding-bottom: calc(24px + var(--safe-bottom));
  }
</style>
