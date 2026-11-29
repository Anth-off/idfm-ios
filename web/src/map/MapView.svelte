<script lang="ts">
  import { Map as MapLibre, Marker, setWorkerUrl } from 'maplibre-gl';
  import 'maplibre-gl/dist/maplibre-gl.css';
  import workerUrl from 'maplibre-gl/dist/maplibre-gl-worker.mjs?url';
  import { onMount } from 'svelte';
  import { mapStyle } from './style.ts';
  import { mapController, PARIS } from './controller.ts';

  let container: HTMLDivElement;
  let failed = $state(false);

  onMount(() => {
    setWorkerUrl(workerUrl);
    let map: MapLibre;
    try {
      map = new MapLibre({
        container,
        style: mapStyle,
        center: [PARIS[1], PARIS[0]],
        zoom: 11.2,
        minZoom: 8,
        maxZoom: 19,
        // L'Île-de-France et un peu autour : inutile de charger le reste du monde.
        maxBounds: [[0.6, 47.7], [4.4, 49.7]],
        attributionControl: { compact: true },
        pitchWithRotate: false,
        dragRotate: false,
        touchPitch: false,
        fadeDuration: 200,
      });
    } catch {
      // Pas de WebGL (vieux navigateur, mode économie) : l'app marche sans carte.
      failed = true;
      return;
    }
    map.touchZoomRotate.disableRotation();
    mapController.attach(map, Marker);
    return () => map.remove();
  });
</script>

<div class="map" bind:this={container} aria-label="Carte" role="region"></div>
{#if failed}
  <div class="no-map">Carte indisponible sur ce navigateur</div>
{/if}

<style>
  .map {
    position: absolute;
    inset: 0;
    background: #12161d;
  }

  .no-map {
    position: absolute;
    inset: 0;
    display: grid;
    place-items: center;
    color: var(--faint);
    font-size: 13px;
  }

  :global(.map-user) {
    width: 22px;
    height: 22px;
    position: relative;
  }

  :global(.map-user .dot) {
    position: absolute;
    inset: 2px;
    border-radius: 50%;
    background: var(--position);
    border: 3px solid #fff;
    box-shadow: 0 2px 8px rgba(0, 0, 0, 0.5);
  }

  :global(.map-user .halo) {
    position: absolute;
    inset: 0;
    border-radius: 50%;
    background: var(--position);
    animation: pulse 2s var(--ease-out) infinite;
  }

  :global(.map-user .cone) {
    display: none;
    position: absolute;
    left: 50%;
    top: 50%;
    width: 60px;
    height: 60px;
    margin: -30px 0 0 -30px;
    background: conic-gradient(from -30deg, rgba(47, 107, 255, 0.45), rgba(47, 107, 255, 0) 60deg, transparent 300deg);
    border-radius: 50%;
    transform: rotate(var(--heading, 0deg));
    mask: radial-gradient(circle, #000 0, #000 55%, transparent 70%);
  }

  :global(.map-user.has-heading .cone) {
    display: block;
  }

  :global(.map-vehicle) {
    position: relative;
    width: 34px;
    height: 34px;
  }

  :global(.map-vehicle .badge) {
    position: absolute;
    inset: 0;
    display: grid;
    place-items: center;
    border-radius: 50%;
    background: var(--line);
    color: var(--line-text);
    font-family: var(--display);
    font-weight: 800;
    font-size: 17px;
    border: 3px solid #0e1116;
    box-shadow: 0 0 0 2px var(--line), 0 6px 18px rgba(0, 0, 0, 0.55), 0 0 24px color-mix(in srgb, var(--line) 55%, transparent);
    transition: transform 0.4s var(--spring);
  }

  :global(.map-vehicle.mode-rer .badge),
  :global(.map-vehicle.mode-train .badge) {
    border-radius: 9px;
  }

  :global(.map-vehicle.mode-bus .badge),
  :global(.map-vehicle.mode-tram .badge) {
    border-radius: 8px;
    font-size: 14px;
  }

  :global(.map-vehicle.docked .badge) {
    transform: scale(1.12);
  }

  :global(.map-vehicle .arrow) {
    position: absolute;
    left: 50%;
    top: 50%;
    width: 0;
    height: 0;
    transform: rotate(var(--bearing, 0deg)) translateY(-27px);
    transform-origin: 0 0;
    transition: transform 0.6s var(--ease-out);
  }

  :global(.map-vehicle .arrow::before) {
    content: '';
    position: absolute;
    left: -7px;
    top: -6px;
    border-left: 7px solid transparent;
    border-right: 7px solid transparent;
    border-bottom: 9px solid var(--line);
    filter: drop-shadow(0 0 2px #0e1116);
  }

  :global(.map-vehicle.docked .arrow) {
    opacity: 0;
  }

  :global(.map-place) {
    width: 28px;
    height: 36px;
    display: grid;
    justify-items: center;
  }

  :global(.map-place span) {
    width: 22px;
    height: 22px;
    border-radius: 50% 50% 50% 0;
    transform: rotate(-45deg);
    background: var(--text);
    border: 5px solid #0e1116;
    box-shadow: 0 4px 12px rgba(0, 0, 0, 0.5);
    animation: drop 0.5s var(--spring);
  }

  @keyframes drop {
    from {
      transform: translateY(-24px) rotate(-45deg);
      opacity: 0;
    }
  }
</style>
