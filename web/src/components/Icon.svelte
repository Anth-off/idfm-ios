<script lang="ts" module>
  // Pictogrammes au trait (24 × 24), dessinés pour l'app.
  const PATHS: Record<string, string> = {
    search: '<circle cx="11" cy="11" r="6.5"/><path d="m16 16 4.5 4.5"/>',
    swap: '<path d="M7 4v16m0 0-3.5-3.5M7 20l3.5-3.5M17 20V4m0 0-3.5 3.5M17 4l3.5 3.5"/>',
    clock: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 2"/>',
    back: '<path d="M15 5l-7 7 7 7"/>',
    chevron: '<path d="m9 5 7 7-7 7"/>',
    down: '<path d="m6 9 6 6 6-6"/>',
    close: '<path d="M6 6l12 12M18 6 6 18"/>',
    locate: '<path d="M12 2.5v3M12 18.5v3M2.5 12h3M18.5 12h3"/><circle cx="12" cy="12" r="6.5"/><circle cx="12" cy="12" r="2.2" fill="currentColor" stroke="none"/>',
    navigate: '<path d="M4 11.5 20 4l-7.5 16-2-6.5z" fill="currentColor" stroke-linejoin="round"/>',
    home: '<path d="M4 11 12 4l8 7"/><path d="M6 10v9.5h4.5V15h3v4.5H18V10"/>',
    work: '<rect x="3.5" y="7.5" width="17" height="12" rx="2.5"/><path d="M9 7.5V6a2 2 0 0 1 2-2h2a2 2 0 0 1 2 2v1.5M3.5 13h17"/>',
    star: '<path d="m12 4 2.4 5 5.4.7-4 3.7 1 5.4L12 16.2 7.2 18.8l1-5.4-4-3.7 5.4-.7z" stroke-linejoin="round"/>',
    recent: '<path d="M4 12a8 8 0 1 0 2.5-5.8"/><path d="M4 4.5V8h3.5M12 8v4l2.5 1.5"/>',
    pin: '<path d="M12 21s-6.5-6.2-6.5-11.2a6.5 6.5 0 0 1 13 0C18.5 14.8 12 21 12 21z"/><circle cx="12" cy="9.8" r="2.3"/>',
    station: '<rect x="5.5" y="3.5" width="13" height="14" rx="3.5"/><path d="M5.5 11h13M9 17.5 7 21m8-3.5 2 3.5"/><circle cx="9" cy="14.3" r=".6" fill="currentColor"/><circle cx="15" cy="14.3" r=".6" fill="currentColor"/>',
    bus: '<rect x="5" y="3.5" width="14" height="15" rx="3"/><path d="M5 12h14M8 18.5V21m8-2.5V21"/><circle cx="8.5" cy="15.3" r=".6" fill="currentColor"/><circle cx="15.5" cy="15.3" r=".6" fill="currentColor"/>',
    walk: '<circle cx="13" cy="4.5" r="1.8"/><path d="m9 21 2.5-6.5 2.5 2.5V21M8 11.5 10 8l3.5 1 2 3.5 2.5.5M10 8l1.5 6.5"/>',
    share: '<path d="M12 15V3.5m0 0L8 7.5m4-4 4 4"/><path d="M6 11H5.5a2 2 0 0 0-2 2v6.5a2 2 0 0 0 2 2h13a2 2 0 0 0 2-2V13a2 2 0 0 0-2-2H18"/>',
    speaker: '<path d="M4 9.5h3.5L12 5.5v13l-4.5-4H4z" stroke-linejoin="round"/><path d="M15.5 9a4 4 0 0 1 0 6M18 6.5a7.5 7.5 0 0 1 0 11"/>',
    mute: '<path d="M4 9.5h3.5L12 5.5v13l-4.5-4H4z" stroke-linejoin="round"/><path d="m16 9.5 5 5m0-5-5 5"/>',
    warning: '<path d="M12 4 21 19.5H3z" stroke-linejoin="round"/><path d="M12 10v4"/><circle cx="12" cy="16.8" r=".6" fill="currentColor"/>',
    check: '<path d="m5 12.5 4.5 4.5L19 7.5"/>',
    blocked: '<circle cx="12" cy="12" r="8.5"/><path d="M8 12h8"/>',
    settings: '<circle cx="12" cy="12" r="3"/><path d="M12 2.8v2.4M12 18.8v2.4M21.2 12h-2.4M5.2 12H2.8M18.5 5.5l-1.7 1.7M7.2 16.8l-1.7 1.7M18.5 18.5l-1.7-1.7M7.2 7.2 5.5 5.5"/>',
    play: '<path d="M8 5.5v13l10.5-6.5z" fill="currentColor" stroke-linejoin="round"/>',
    stop: '<rect x="6.5" y="6.5" width="11" height="11" rx="2" fill="currentColor"/>',
    refresh: '<path d="M19.5 12a7.5 7.5 0 1 1-2.2-5.3M19.5 4.5V9H15"/>',
    accessible: '<circle cx="12" cy="4.5" r="1.8"/><path d="M12 7.5v6h5l2 5.5M12 10.5h5"/><path d="M8.5 10.8a5.5 5.5 0 1 0 6.8 7.4"/>',
    layers: '<path d="m12 4 8.5 4.5L12 13 3.5 8.5z" stroke-linejoin="round"/><path d="m3.5 12.5 8.5 4.5 8.5-4.5M3.5 16.5 12 21l8.5-4.5"/>',
    list: '<path d="M9 6.5h11M9 12h11M9 17.5h11"/><circle cx="4.8" cy="6.5" r=".9" fill="currentColor"/><circle cx="4.8" cy="12" r=".9" fill="currentColor"/><circle cx="4.8" cy="17.5" r=".9" fill="currentColor"/>',
    info: '<circle cx="12" cy="12" r="8.5"/><path d="M12 11v5.5"/><circle cx="12" cy="7.8" r=".7" fill="currentColor"/>',
    phone: '<rect x="7" y="2.5" width="10" height="19" rx="2.5"/><path d="M10.5 18.5h3"/>',
    message: '<path d="M4 6.5A2.5 2.5 0 0 1 6.5 4h11A2.5 2.5 0 0 1 20 6.5v8a2.5 2.5 0 0 1-2.5 2.5H10l-4.5 3.5V17A2.5 2.5 0 0 1 4 14.5z" stroke-linejoin="round"/>',
    copy: '<rect x="8.5" y="8.5" width="11" height="11" rx="2.5"/><path d="M15.5 8.5V6.5a2 2 0 0 0-2-2h-7a2 2 0 0 0-2 2v7a2 2 0 0 0 2 2h2"/>',
    flag: '<path d="M6 21V4.5m0 0h10.5l-2 4 2 4H6"/>',
    dot: '<circle cx="12" cy="12" r="3.5" fill="currentColor" stroke="none"/>',
    works: '<path d="M10.2 4h3.6l4.7 15.5h-13z" stroke-linejoin="round"/><path d="M3.5 19.5h17M8.1 13.5h7.8M9.4 9h5.2"/>',
    trash: '<path d="M5 7h14M10 7V5h4v2M7 7l1 13h8l1-13"/>',
  };
</script>

<script lang="ts">
  let { name, size = 20, stroke = 2, label = '' }: { name: string; size?: number; stroke?: number; label?: string } = $props();
</script>

<svg
  class="icon"
  width={size}
  height={size}
  viewBox="0 0 24 24"
  fill="none"
  stroke="currentColor"
  stroke-width={stroke}
  stroke-linecap="round"
  stroke-linejoin="round"
  role={label ? 'img' : undefined}
  aria-label={label || undefined}
  aria-hidden={label ? undefined : 'true'}
>
  {@html PATHS[name] ?? PATHS.dot}
</svg>

<style>
  .icon {
    flex: none;
    display: block;
  }
</style>
