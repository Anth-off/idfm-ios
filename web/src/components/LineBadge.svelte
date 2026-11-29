<script lang="ts">
  import type { Line } from '../lib/types.ts';

  // La pastille d'une ligne, comme sur les plans IDFM : rond pour le métro, carré arrondi pour le RER
  // et les trains, rectangle pour le tram et le bus.
  let { line, size = 'md', dim = false }: { line: Pick<Line, 'code' | 'mode' | 'color' | 'textColor' | 'name'>; size?: 'sm' | 'md' | 'lg' | 'xl'; dim?: boolean } = $props();

  const label = $derived(line.mode === 'tram' && !line.code.toUpperCase().startsWith('T') ? `T${line.code}` : line.code);
  const shape = $derived(line.mode === 'metro' ? 'round' : line.mode === 'rer' || line.mode === 'train' ? 'square' : 'rect');
  const long = $derived(label.length > 3);
</script>

<span
  class="badge {shape} {size}"
  class:long
  class:dim
  style:--bg={`#${line.color}`}
  style:--fg={`#${line.textColor}`}
  title={line.name}
  aria-label={line.name}
>
  {label}
</span>

<style>
  .badge {
    display: inline-grid;
    place-items: center;
    flex: none;
    background: var(--bg);
    color: var(--fg);
    font-family: var(--display);
    font-weight: 800;
    line-height: 1;
    letter-spacing: -0.01em;
    white-space: nowrap;
    transition: opacity 0.2s;
  }

  .dim {
    opacity: 0.45;
  }

  .sm {
    --h: 20px;
    font-size: 13px;
  }

  .md {
    --h: 26px;
    font-size: 17px;
  }

  .lg {
    --h: 34px;
    font-size: 22px;
  }

  .xl {
    --h: 46px;
    font-size: 30px;
  }

  .badge {
    height: var(--h);
    min-width: var(--h);
  }

  .round {
    border-radius: 999px;
    padding: 0 calc(var(--h) * 0.18);
  }

  .square {
    border-radius: calc(var(--h) * 0.24);
    padding: 0 calc(var(--h) * 0.2);
  }

  .rect {
    border-radius: calc(var(--h) * 0.18);
    padding: 0 calc(var(--h) * 0.26);
    min-width: calc(var(--h) * 1.3);
  }

  .long {
    font-size: calc(var(--h) * 0.5);
    padding: 0 calc(var(--h) * 0.28);
  }
</style>
