<script lang="ts">
  import { onMount } from 'svelte';
  import { fly, fade, scale, slide } from 'svelte/transition';
  import { app } from '../lib/app.svelte.ts';
  import * as F from '../lib/format.ts';
  import * as geo from '../lib/geo.ts';
  import { guidance } from '../lib/guidance.svelte.ts';
  import * as live from '../lib/live.ts';
  import { alightingStop, boardingStop, coordinate, destination, type LatLon } from '../lib/types.ts';
  import Icon from '../components/Icon.svelte';
  import LineBadge from '../components/LineBadge.svelte';
  import Sheet, { type Snap } from '../components/Sheet.svelte';
  import { mapController } from '../map/controller.ts';

  let snap = $state<Snap>('peek');
  let following = $state(true);
  let layout = $state({ bottom: 0, left: 0 });
  let confirmStop = $state(false);
  let copied = $state(false);
  let topHeight = $state(140);

  const p = $derived(guidance.progress);
  const t = $derived(guidance.texts);
  const j = $derived(guidance.journey);
  const info = $derived(guidance.boardingInfo);
  const riding = $derived(p?.phase === 'riding');
  const nextLeg = $derived(p?.nextTransitLeg ?? null);
  const accent = $derived(t?.line ? `#${t.line.color}` : '#8A93A3');
  const minutesLeft = $derived(p ? F.minutes(p.remaining) : 0);
  const delayMinutes = $derived(Math.round(guidance.delay / 60_000));
  const stopLabel = $derived.by(() => {
    const s = guidance.stop;
    if (s.kind === 'docked') return `À quai · ${F.shortName(s.stop.name)}`;
    if (s.kind === 'arriving') return `Arrivée à ${F.shortName(s.stop.name)}`;
    if (s.kind === 'departing') return `Départ de ${F.shortName(s.stop.name)}`;
    return p?.nextStop ? `Prochain arrêt · ${F.shortName(p.nextStop.name)}` : '';
  });
  const distanceToTarget = $derived.by(() => {
    if (!p || riding || guidance.demo || !guidance.gps) return null;
    const target = nextLeg ? coordinate(boardingStop(nextLeg)) : (j ? coordinate(destination(j)) : null);
    return target ? geo.distance(guidance.gps.point, target) : null;
  });

  onMount(() => {
    if (!guidance.active && !guidance.resume()) {
      app.navigate({ name: 'home' }, { replace: true });
      return;
    }
    mapController.showPlace(null);
    mapController.onFollowChange = (on) => { following = on; };
    if (guidance.journey) mapController.fitJourney(guidance.journey, false);
    const followSoon = setTimeout(() => recenter(), 1400);

    // La rame et le point bleu glissent à chaque image ; le reste se met à jour chaque seconde.
    let raf = 0;
    let last = 0;
    const frame = (time: number) => {
      raf = requestAnimationFrame(frame);
      if (time - last < 50) return;
      last = time;
      const progress = guidance.liveProgress();
      if (!progress) return;
      const leg = progress.leg;
      if (progress.phase === 'riding' && leg?.line && progress.position) {
        const bearing = geo.directionAt(progress.position, leg.path.length >= 2 ? leg.path : []);
        mapController.setVehicle(progress.position, leg.line, bearing, guidance.stop.kind === 'docked' ? 'docked' : 'moving');
      } else {
        mapController.setVehicle(null, null, null);
      }
      const gps = !guidance.demo && guidance.gps && Date.now() - guidance.gps.at < 30_000 ? guidance.gps : null;
      if (gps) mapController.setUser(gps.point, gps.accuracy, gps.heading);
      else if (progress.phase !== 'riding' && progress.position) mapController.setUser(progress.position, null, null);
      else mapController.setUser(null);
    };
    raf = requestAnimationFrame(frame);
    return () => {
      cancelAnimationFrame(raf);
      clearTimeout(followSoon);
      mapController.onFollowChange = () => {};
      mapController.follow(null);
      mapController.setVehicle(null, null, null);
      mapController.setUser(null);
      mapController.showPlatform(null);
    };
  });

  // Le tracé : la partie déjà faite s'estompe ; le quai à rejoindre est dessiné à la longueur des rames.
  $effect(() => {
    const journey = guidance.journey;
    const progress = guidance.progress;
    if (!journey || !progress) return;
    mapController.showGuidance(journey, progress.legIndex, progress.phase === 'riding' ? progress.position : null);
  });

  $effect(() => {
    const progress = guidance.progress;
    const showQuay = progress && (progress.phase === 'waiting' || progress.phase === 'walking' || progress.phase === 'transfer' || progress.phase === 'notStarted');
    mapController.showPlatform(showQuay ? progress.nextTransitLeg : null);
  });

  // La carte se cadre entre le bandeau du haut et le panneau du bas.
  $effect(() => {
    mapController.setPadding({ top: topHeight + 28, bottom: layout.bottom + 16, left: layout.left + 16, right: 20 });
  });

  // Un message d'information s'efface tout seul ; un avertissement reste jusqu'à ce qu'on le ferme.
  $effect(() => {
    const notice = guidance.notice;
    if (!notice || notice.kind === 'warning' || notice.kind === 'blocked') return;
    const timer = setTimeout(() => {
      if (guidance.notice === notice) guidance.notice = null;
    }, 9000);
    return () => clearTimeout(timer);
  });

  // La caméra suit la rame quand on est dedans, sinon le voyageur.
  $effect(() => {
    if (following) recenter(riding);
  });

  function recenter(isRiding = riding) {
    const progress = guidance.liveProgress();
    const point: LatLon | null = isRiding ? progress?.position ?? null : guidance.userPoint();
    mapController.follow(isRiding ? 'vehicle' : 'user', point, isRiding ? 14.8 : 16.2);
  }

  async function share() {
    const created = await guidance.startShare();
    if (created) snap = 'full';
  }

  function smsHref(url: string) {
    return `sms:?&body=${encodeURIComponent(guidance.shareMessage(url))}`;
  }

  async function copy(url: string) {
    try {
      await navigator.clipboard.writeText(guidance.shareMessage(url));
      copied = true;
      setTimeout(() => { copied = false; }, 2000);
    } catch {
      app.showToast('Copie impossible : sélectionnez le lien à la main.');
    }
  }

  async function nativeShare(url: string) {
    try {
      await navigator.share({ title: 'Mon trajet en direct', text: guidance.shareMessage(url) });
    } catch {
      // Partage annulé.
    }
  }

  async function stop() {
    await guidance.stopGuidance();
    app.navigate({ name: 'home' }, { replace: true });
  }
</script>

{#if j && p && t}
  <div class="top" style:--left={`${layout.left}px`} bind:clientHeight={topHeight}>
    {#key `${t.phase}-${p.legIndex}`}
      <section class="instruction" style:--accent={accent} in:fly={{ y: -16, duration: 420 }} aria-live="polite">
        <div class="main">
          <p class="caption">
            {#if t.line}<LineBadge line={t.line} size="sm" />{/if}
            <span>{t.caption}</span>
          </p>
          <h2 class="display headline">{t.headline}</h2>
          {#if p.currentInstruction && !riding}<p class="hint">{p.currentInstruction}</p>{/if}
          {#if t.next}<p class="next">{t.next}</p>{/if}
        </div>
        {#if t.bigValue}
          <div class="big">
            {#key t.bigValue}<span class="display value" in:scale={{ start: 0.7, duration: 320 }}>{t.bigValue}</span>{/key}
            <span class="unit">{t.bigUnit}</span>
          </div>
        {:else}
          <div class="big done"><Icon name="check" size={34} stroke={3} /></div>
        {/if}
      </section>
    {/key}

    {#if guidance.notice}
      <div class="notice {guidance.notice.kind}" transition:fly={{ y: -8, duration: 260 }}>
        <Icon name={guidance.notice.kind === 'warning' || guidance.notice.kind === 'blocked' ? 'warning' : guidance.notice.kind === 'live' ? 'check' : 'info'} size={16} />
        <span>{guidance.notice.text}</span>
        <button onclick={() => (guidance.notice = null)} aria-label="Fermer le message"><Icon name="close" size={14} /></button>
      </div>
    {/if}
  </div>

  <div class="map-buttons" class:hidden={snap === 'full' && layout.left === 0} style:bottom={`${layout.bottom + 14}px`} style:--left={`${layout.left}px`}>
    <button class="icon-button" onclick={() => guidance.setVoice(!app.voice)} aria-label={app.voice ? 'Couper les annonces vocales' : 'Activer les annonces vocales'} aria-pressed={app.voice}>
      <Icon name={app.voice ? 'speaker' : 'mute'} size={19} />
    </button>
    {#if !following}
      <button class="icon-button recenter" onclick={() => { following = true; recenter(); }} aria-label="Recentrer" transition:scale={{ duration: 200 }}>
        <Icon name="navigate" size={18} />
      </button>
    {/if}
  </div>

  <Sheet bind:snap onlayout={(l) => (layout = l)} topInset={topHeight + 22} label="Détails du guidage">
    {#snippet header()}
      <div class="status">
        <div class="eta">
          <span class="display">{F.time(j.arrival)}</span>
          <span class="muted">arrivée · {minutesLeft} min</span>
          {#if delayMinutes >= 2}<span class="late">+{delayMinutes} min</span>{:else if delayMinutes <= -2}<span class="early">{delayMinutes} min</span>{/if}
        </div>
        <div class="gps" title="Localisation">
          {#if guidance.demo}<span class="pill warn">Démo ×8</span>
          {:else if guidance.gpsStatus === 'ok'}<span class="pill ok"><span class="dot"></span>GPS</span>
          {:else if guidance.gpsStatus === 'weak'}<span class="pill">GPS faible</span>
          {:else if guidance.gpsStatus === 'denied'}<span class="pill warn">Sans GPS</span>
          {:else}<span class="pill">GPS…</span>{/if}
        </div>
      </div>
      <div class="progress" aria-hidden="true"><span style:width={`${Math.round(p.journeyFraction * 1000) / 10}%`} style:background={accent}></span></div>
    {/snippet}

    <div class="content">
      {#if riding && p.leg}
        <section class="ride card">
          <p class="eyebrow" style:color={accent}>{stopLabel}</p>
          <ol class="stops">
            {#each p.upcomingStops as stop, i (stop.id + stop.arrival)}
              {@const last = stop.id === alightingStop(p.leg)?.id}
              <li class:last class:next={i === 0} in:fly={{ x: 12, duration: 260 }}>
                <span class="tick" style:--accent={accent}></span>
                <span class="name">{F.shortName(stop.name)}</span>
                <span class="when">{last ? 'Descendez' : ''} {F.time(stop.arrival)}</span>
              </li>
            {/each}
          </ol>
          <button class="chip" onclick={() => guidance.alightNow()}><Icon name="walk" size={15} /> Je suis descendu</button>
        </section>
      {:else if p.phase !== 'arrived' && nextLeg?.line}
        <section class="board card">
          <div class="board-line">
            <LineBadge line={nextLeg.line} size="lg" />
            <div>
              <p class="strong">{nextLeg.line.name} · {F.time(nextLeg.departure)}</p>
              <p class="muted">depuis {F.shortName(boardingStop(nextLeg)?.name)}</p>
            </div>
            <span class="countdown display">{F.countdown(nextLeg.departure, guidance.now)}</span>
          </div>
          {#if info}
            <p class="platform" class:known={Boolean(info.platform)}>
              <Icon name={info.platform ? 'flag' : 'info'} size={15} />
              {live.boardingTitle(info)}{#if live.boardingDetail(info)}<span class="muted"> · {live.boardingDetail(info)}</span>{/if}
            </p>
          {/if}
          {#if distanceToTarget !== null}
            <p class="muted small">À {F.distance(distanceToTarget)} de {F.shortName(boardingStop(nextLeg)?.name)}</p>
          {/if}
          <button class="chip" onclick={() => guidance.boardNow()}><Icon name="station" size={15} /> Je suis dans {nextLeg.line.name}</button>
        </section>
      {:else if p.phase === 'arrived'}
        <section class="arrived card" in:scale={{ start: 0.94, duration: 380 }}>
          <span class="check"><Icon name="check" size={28} stroke={3} /></span>
          <p class="display">Vous êtes arrivé</p>
          <p class="muted">{F.shortName(destination(j)?.name)} · {F.time(j.arrival)}</p>
          <button class="primary" onclick={stop}>Terminer</button>
        </section>
      {/if}

      {#if p.phase !== 'arrived'}
        <section class="share card">
          <div class="share-head">
            <span class="glyph"><Icon name="share" size={18} /></span>
            <div>
              <p class="strong">Partager mon trajet</p>
              <p class="muted small">Un lien suivi en direct, sur n'importe quel téléphone</p>
            </div>
          </div>
          {#if guidance.share}
            <div class="share-link" transition:slide={{ duration: 240 }}>
              <a href={guidance.share.url} target="_blank" rel="noopener">{guidance.share.url.replace(/^https?:\/\//, '')}</a>
              <div class="share-actions">
                <a class="chip" href={smsHref(guidance.share.url)}><Icon name="message" size={15} /> SMS</a>
                <button class="chip" onclick={() => copy(guidance.share!.url)}><Icon name={copied ? 'check' : 'copy'} size={15} /> {copied ? 'Copié' : 'Copier'}</button>
                {#if 'share' in navigator}<button class="chip" onclick={() => nativeShare(guidance.share!.url)}><Icon name="share" size={15} /> Envoyer</button>{/if}
                <button class="chip off" onclick={() => guidance.stopShare()}>Arrêter</button>
              </div>
            </div>
          {:else}
            <button class="chip" onclick={share} disabled={guidance.sharing || guidance.demo}>
              {guidance.demo ? 'Indisponible en démo' : guidance.sharing ? 'Création du lien…' : 'Créer le lien'}
            </button>
          {/if}
        </section>

        <section class="actions">
          <button class="chip" onclick={() => guidance.replan('demande')} disabled={guidance.replanning}>
            <Icon name="refresh" size={15} /> {guidance.replanning ? 'Recherche…' : 'Nouvel itinéraire'}
          </button>
          {#if !guidance.alertsGranted}
            <button class="chip" onclick={() => guidance.enableAlerts()}><Icon name="info" size={15} /> Alertes écran verrouillé</button>
          {/if}
          {#if confirmStop}
            <button class="chip danger" onclick={stop} transition:fade={{ duration: 150 }}>Confirmer l'arrêt</button>
          {:else}
            <button class="chip off" onclick={() => (confirmStop = true)}><Icon name="stop" size={13} /> Arrêter le guidage</button>
          {/if}
        </section>
      {/if}
    </div>
  </Sheet>
{/if}

<style>
  .top {
    position: fixed;
    z-index: 20;
    top: calc(var(--safe-top) + 10px);
    left: 12px;
    right: 12px;
    display: flex;
    flex-direction: column;
    gap: 8px;
    pointer-events: none;
  }

  @media (min-width: 960px) {
    .top {
      left: calc(var(--left) + 16px);
      right: 16px;
      max-width: 560px;
    }
  }

  .instruction,
  .notice {
    pointer-events: auto;
  }

  .instruction {
    display: flex;
    gap: 14px;
    align-items: stretch;
    padding: 14px 16px;
    border-radius: 24px;
    background: rgba(23, 27, 35, 0.94);
    backdrop-filter: blur(14px);
    -webkit-backdrop-filter: blur(14px);
    box-shadow: 0 14px 40px rgba(0, 0, 0, 0.5), inset 0 0 0 1px rgba(255, 255, 255, 0.04);
    border-left: 5px solid var(--accent);
  }

  .main {
    flex: 1;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 4px;
  }

  .caption {
    display: flex;
    align-items: center;
    gap: 8px;
    font-size: 13px;
    font-weight: 600;
    color: var(--secondary);
  }

  .headline {
    font-size: 30px;
    line-height: 1.02;
    overflow-wrap: anywhere;
  }

  .hint {
    font-size: 13px;
    color: var(--secondary);
  }

  .next {
    font-size: 13px;
    color: var(--muted);
  }

  .big {
    display: flex;
    flex-direction: column;
    align-items: center;
    justify-content: center;
    min-width: 64px;
    padding-left: 12px;
    border-left: 1px solid var(--divider);
  }

  .value {
    font-size: 52px;
  }

  .unit {
    font-family: var(--display);
    font-weight: 700;
    font-size: 15px;
    color: var(--secondary);
  }

  .big.done {
    color: var(--live);
  }

  .notice {
    display: flex;
    align-items: center;
    gap: 10px;
    padding: 10px 12px 10px 14px;
    border-radius: 16px;
    font-size: 13px;
    font-weight: 600;
    background: rgba(31, 36, 48, 0.95);
    backdrop-filter: blur(10px);
    -webkit-backdrop-filter: blur(10px);
    color: var(--secondary);
    box-shadow: 0 10px 30px rgba(0, 0, 0, 0.4);
  }

  .notice span {
    flex: 1;
  }

  .notice.warning {
    background: rgba(42, 33, 19, 0.96);
    color: var(--warning-text);
  }

  .notice.blocked {
    background: rgba(44, 22, 24, 0.96);
    color: #ffc9c9;
  }

  .notice.live {
    background: rgba(19, 38, 31, 0.96);
    color: var(--live);
  }

  .notice button {
    display: grid;
    place-items: center;
    width: 26px;
    height: 26px;
    border-radius: 50%;
    opacity: 0.7;
  }

  .map-buttons {
    position: fixed;
    z-index: 15;
    right: 14px;
    display: flex;
    flex-direction: column;
    gap: 10px;
    transition: bottom 0.5s var(--spring), opacity 0.25s;
  }

  .map-buttons.hidden {
    opacity: 0;
    pointer-events: none;
  }

  .map-buttons .icon-button {
    width: 46px;
    height: 46px;
    background: rgba(23, 27, 35, 0.94);
    box-shadow: 0 8px 22px rgba(0, 0, 0, 0.45);
  }

  .recenter {
    color: var(--position);
  }

  .status {
    display: flex;
    align-items: center;
    justify-content: space-between;
    padding: 0 18px 10px;
  }

  .eta {
    display: flex;
    align-items: baseline;
    gap: 8px;
  }

  .eta .display {
    font-size: 30px;
  }

  .late {
    color: var(--warning);
    font-weight: 700;
    font-size: 13px;
  }

  .early {
    color: var(--live);
    font-weight: 700;
    font-size: 13px;
  }

  .pill {
    display: inline-flex;
    align-items: center;
    gap: 6px;
    padding: 4px 9px;
    border-radius: 999px;
    background: var(--chip);
    font-size: 11px;
    font-weight: 700;
    letter-spacing: 0.05em;
    color: var(--muted);
  }

  .pill.ok {
    background: var(--live-bg);
    color: var(--live);
  }

  .pill.warn {
    background: var(--warning-bg);
    color: var(--warning);
  }

  .pill .dot {
    width: 6px;
    height: 6px;
    border-radius: 50%;
    background: currentColor;
    animation: live-dot 1.6s ease-in-out infinite;
  }

  .progress {
    height: 3px;
    margin: 0 18px 12px;
    border-radius: 2px;
    background: var(--track);
    overflow: hidden;
  }

  .progress span {
    display: block;
    height: 100%;
    border-radius: 2px;
    transition: width 1s linear;
  }

  .content {
    display: flex;
    flex-direction: column;
    gap: 10px;
    padding: 0 16px;
  }

  .strong {
    font-weight: 700;
  }

  .small {
    font-size: 13px;
  }

  .ride,
  .board,
  .share,
  .arrived {
    display: flex;
    flex-direction: column;
    gap: 12px;
  }

  .stops {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
  }

  .stops li {
    display: grid;
    grid-template-columns: 18px 1fr auto;
    align-items: center;
    gap: 10px;
    padding: 7px 0;
    color: var(--secondary);
  }

  .stops li.next {
    color: var(--text);
    font-weight: 700;
  }

  .stops li.last .name {
    color: var(--text);
    font-weight: 800;
  }

  .tick {
    width: 12px;
    height: 12px;
    border-radius: 50%;
    border: 3px solid var(--accent);
    background: var(--bg);
    justify-self: center;
  }

  .last .tick {
    background: var(--text);
    border-color: var(--text);
  }

  .when {
    font-size: 13px;
    color: var(--muted);
    font-variant-numeric: tabular-nums;
  }

  .last .when {
    color: var(--live);
    font-weight: 700;
  }

  .board-line {
    display: flex;
    align-items: center;
    gap: 12px;
  }

  .board-line > div {
    flex: 1;
    min-width: 0;
  }

  .countdown {
    font-size: 26px;
    color: var(--live);
  }

  .platform {
    display: inline-flex;
    align-items: center;
    gap: 8px;
    align-self: flex-start;
    padding: 7px 12px;
    border-radius: 12px;
    background: var(--raised);
    color: var(--secondary);
    font-weight: 700;
  }

  .platform.known {
    background: var(--live-bg);
    color: var(--live);
    font-size: 17px;
  }

  .arrived {
    align-items: center;
    text-align: center;
    padding: 22px 16px;
  }

  .arrived .display {
    font-size: 30px;
  }

  .check {
    display: grid;
    place-items: center;
    width: 58px;
    height: 58px;
    border-radius: 50%;
    background: var(--live-bg);
    color: var(--live);
  }

  .share-head {
    display: flex;
    align-items: center;
    gap: 12px;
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

  .share .chip {
    align-self: flex-start;
  }

  .share-link {
    display: flex;
    flex-direction: column;
    gap: 10px;
  }

  .share-link a:not(.chip) {
    color: var(--position);
    font-weight: 600;
    word-break: break-all;
  }

  .share-actions,
  .actions {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }

  .share-actions .chip {
    text-decoration: none;
  }

  .chip:disabled {
    opacity: 0.5;
  }

  .chip.danger {
    background: var(--blocked-bg);
    border-color: var(--blocked);
    color: var(--blocked);
  }
</style>
