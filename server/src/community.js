// Signalements des voyageurs : un retard, un train supprimé, un trafic interrompu, signalés avant
// qu'Île-de-France Mobilités ne les annonce. Regroupés par ligne, sens et nature ; confirmés ou
// contestés par les autres voyageurs ; oubliés au bout d'un moment.

export const KINDS = {
  delay: { label: 'un retard', lifetime: 30 * 60_000 },
  cancelled: { label: 'un train supprimé', lifetime: 45 * 60_000 },
  interrupted: { label: 'un trafic interrompu', lifetime: 60 * 60_000 },
};

export const POSITIONS = ['tete', 'milieu', 'queue', 'partout'];

/** Texte comparable : minuscules, sans accents ni ponctuation. */
export function normalized(text) {
  return String(text ?? '')
    .toLowerCase()
    .normalize('NFD')
    .replace(/[̀-ͯ]/g, '')
    .replace(/[^a-z0-9]+/g, ' ')
    .trim();
}

/** Clé d'une ligne : son identifiant IDFM quand on l'a, sinon mode et code. */
export function lineKey(line) {
  if (typeof line?.id === 'string' && /^line:[A-Za-z0-9:_-]{1,80}$/.test(line.id)) return line.id;
  return `${normalized(line?.mode) || 'ligne'}:${normalized(line?.code)}`;
}

export function groupKey(key, direction, kind) {
  return `${key}|${normalized(direction)}|${kind}`;
}

/** Ce qu'on garde d'une ligne pour l'afficher (pastille aux couleurs officielles). */
export function cleanLine(line) {
  const hex = (value) => (typeof value === 'string' && /^[0-9A-Fa-f]{6}$/.test(value) ? value.toUpperCase() : null);
  const text = (value, max) => (typeof value === 'string' ? value.trim().slice(0, max) : '');
  return {
    id: typeof line?.id === 'string' ? line.id.slice(0, 100) : null,
    code: text(line?.code, 20),
    mode: text(line?.mode, 20) || 'other',
    modeName: text(line?.modeName, 40),
    colorHex: hex(line?.colorHex) ?? '8A93A3',
    textColorHex: hex(line?.textColorHex) ?? 'FFFFFF',
    direction: text(line?.direction, 120),
  };
}

function median(values) {
  if (values.length === 0) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const middle = Math.floor(sorted.length / 2);
  return sorted.length % 2 ? sorted[middle] : Math.round((sorted[middle - 1] + sorted[middle]) / 2);
}

/**
 * Les signalements en cours, regroupés.
 * @param {object[]} reports lignes de la table reports (récentes)
 * @param {object[]} votes lignes de la table report_votes (récentes)
 * @param {object} options now, viewerId (pour « mon vote »), lineKeys (filtre)
 */
export function activeGroups(reports, votes, { now, viewerId = null, lineKeys = null } = {}) {
  const groups = new Map();
  for (const report of reports) {
    if (lineKeys && !lineKeys.has(report.line_key)) continue;
    const kind = KINDS[report.kind];
    if (!kind) continue;
    let group = groups.get(report.group_key);
    if (!group) {
      group = {
        key: report.group_key, lineKey: report.line_key, kind: report.kind, line: JSON.parse(report.line),
        direction: report.direction || null, reporters: new Set(), minutes: [], stops: [], firstAt: report.created_at,
        lastAt: report.created_at, confirms: new Set(), denials: new Set(), mine: false,
      };
      groups.set(report.group_key, group);
    }
    group.reporters.add(report.user_id);
    if (report.minutes) group.minutes.push(report.minutes);
    if (report.stop && !group.stops.includes(report.stop)) group.stops.push(report.stop);
    group.lastAt = Math.max(group.lastAt, report.created_at);
    if (report.user_id === viewerId) group.mine = true;
  }
  let myVotes = new Map();
  for (const vote of votes) {
    const group = groups.get(vote.group_key);
    if (!group || vote.created_at < group.firstAt) continue;
    if (vote.user_id === viewerId) myVotes.set(vote.group_key, vote.vote > 0 ? 'confirm' : 'deny');
    if (group.reporters.has(vote.user_id)) continue;
    if (vote.vote > 0) {
      group.confirms.add(vote.user_id);
      group.lastAt = Math.max(group.lastAt, vote.created_at);
    } else {
      group.denials.add(vote.user_id);
    }
  }
  const result = [];
  for (const group of groups.values()) {
    const count = group.reporters.size + group.confirms.size;
    // Oublié passé sa durée de vie, ou contesté par plus de voyageurs qu'il n'en a convaincu.
    if (now - group.lastAt > KINDS[group.kind].lifetime || group.denials.size >= count) continue;
    result.push({
      key: group.key,
      line: group.line,
      direction: group.direction,
      kind: group.kind,
      minutes: group.kind === 'delay' ? median(group.minutes) : null,
      stops: group.stops.slice(-3),
      count,
      confirmed: count >= 2,
      firstAt: new Date(group.firstAt).toISOString(),
      lastAt: new Date(group.lastAt).toISOString(),
      mine: group.mine,
      myVote: myVotes.get(group.key) ?? null,
      lineKey: group.lineKey,
    });
  }
  return result.sort((a, b) => Date.parse(b.lastAt) - Date.parse(a.lastAt));
}

/** « 3 voyageurs signalent un retard (~10 min) sur le RER C vers Pontoise ». */
export function describe(group) {
  const who = group.count >= 2 ? `${group.count} voyageurs signalent` : 'Un voyageur signale';
  const what = group.kind === 'delay' && group.minutes ? `un retard (~${group.minutes} min)` : KINDS[group.kind].label;
  const line = lineLabel(group.line);
  const toward = group.direction ? ` vers ${group.direction}` : '';
  return `${who} ${what} sur ${line}${toward}`;
}

export function lineLabel(line) {
  const mode = String(line?.mode ?? '').toLowerCase();
  const names = { metro: 'la ligne', rer: 'le RER', tram: 'le tram', train: 'la ligne', bus: 'le bus', cable: 'le câble' };
  return `${names[mode] ?? 'la ligne'} ${line?.code ?? ''}`.trim();
}
