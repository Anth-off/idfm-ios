// L'info trafic de toutes les lignes, bus compris : l'API « Info trafic » de PRIM (requête globale, la même info que
// les comptes des lignes sur les réseaux sociaux, à la source), relue toutes les 2 minutes en une seule requête pour
// tous les voyageurs (quota à part : 18 000 par jour). Les perturbations sont rangées par ligne : en cours, à venir,
// simples informations ; avec les arrêts touchés et des textes nettoyés.
import { parisTime } from './prim.js';

export const ADRESSE = 'https://prim.iledefrance-mobilites.fr/marketplace/disruptions_bulk/disruptions/v2';
const MODES = { Metro: 'metro', RapidTransit: 'rer', LocalTrain: 'train', Tramway: 'tram', Bus: 'bus', Funicular: 'cable', CableWay: 'cable' };
const NOMS_MODES = { metro: 'Métro', rer: 'RER', train: 'Transilien', tram: 'Tramway', bus: 'Bus', cable: 'Câble', other: 'Ligne' };
const NIVEAUX = { BLOQUANTE: 'blocked', PERTURBEE: 'disrupted', INFORMATION: 'info' };
const CAUSES = { TRAVAUX: 'works', PERTURBATION: 'disruption', INFORMATION: 'information' };
const GRAVITE = { blocked: 2, disrupted: 1, info: 0 };
const A_VENIR = 7 * 86_400_000;

const ENTITES = { nbsp: ' ', amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", rsquo: '’', lsquo: '‘', laquo: '«', raquo: '»',
  eacute: 'é', egrave: 'è', ecirc: 'ê', agrave: 'à', acirc: 'â', ccedil: 'ç', ocirc: 'ô', ucirc: 'û', icirc: 'î', euro: '€', hellip: '…' };

/** Le texte d'un message HTML de PRIM : paragraphes en lignes, balises et styles retirés, entités décodées. */
export function texteBrut(html) {
  return String(html ?? '')
    .replace(/<\s*br\s*\/?>/gi, '\n')
    .replace(/<\/\s*(p|div|li|h\d)\s*>/gi, '\n')
    .replace(/<li[^>]*>/gi, '• ')
    .replace(/<[^>]+>/g, '')
    .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)))
    .replace(/&#x([0-9a-f]+);/gi, (_, n) => String.fromCodePoint(parseInt(n, 16)))
    .replace(/&([a-z]+);/gi, (tout, nom) => ENTITES[nom.toLowerCase()] ?? tout)
    .replace(/[ \t ]+/g, ' ')
    .split('\n').map((ligne) => ligne.trim()).filter(Boolean).join('\n');
}

/** Le titre sans le nom de la ligne devant (« Métro 13 : Incident… » → « Incident… »), la ligne étant déjà affichée. */
export function titreCourt(titre) {
  const sans = String(titre ?? '')
    .replace(/^[\p{Extended_Pictographic}️‍\s]+/u, '')
    .replace(/^(m[ée]tro|rer|ligne|lignes|bus|tramway|tram|noctilien|transilien)\s*[A-Z0-9]{1,5}(\s*,\s*[A-Z0-9]{1,5})*\s*[:\-–]\s*/iu, '')
    .trim();
  return sans || String(titre ?? '').trim();
}

const iso = (ms) => (ms === null || ms === undefined ? null : new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z'));

/** La réponse de PRIM rangée : les perturbations par identifiant, les lignes avec ce qui les touche. */
export function lireInfoTrafic(body) {
  const perturbations = new Map();
  for (const brute of body?.disruptions ?? []) {
    const periodes = (brute.applicationPeriods ?? [])
      .map((p) => ({ debut: parisTime(p.begin), fin: parisTime(p.end) }))
      .filter((p) => p.debut !== null && p.fin !== null && p.fin > p.debut)
      .sort((a, b) => a.debut - b.debut);
    perturbations.set(brute.id, {
      id: brute.id,
      niveau: NIVEAUX[brute.severity] ?? 'info',
      cause: CAUSES[brute.cause] ?? 'information',
      titre: String(brute.title ?? '').trim(),
      resume: brute.shortMessage ? String(brute.shortMessage).trim() : null,
      message: texteBrut(brute.message),
      periodes,
      majLe: parisTime(brute.lastUpdate),
      actualite: (brute.tags ?? []).includes('Actualité'),
    });
  }
  const lignes = new Map();
  for (const brute of body?.lines ?? []) {
    if (!brute?.id) continue;
    const toute = new Set();
    const arrets = new Map();
    for (const objet of brute.impactedObjects ?? []) {
      for (const id of objet.disruptionIds ?? []) {
        if (objet.type === 'line' || objet.type === 'network') toute.add(id);
        else if (objet.type === 'stop_point' && objet.name) {
          if (!arrets.has(id)) arrets.set(id, []);
          const noms = arrets.get(id);
          if (!noms.includes(objet.name)) noms.push(objet.name);
        }
      }
    }
    const mode = MODES[brute.mode] ?? 'other';
    lignes.set(brute.id, {
      id: brute.id,
      code: String(brute.shortName ?? brute.name ?? '?'),
      mode,
      reseau: brute.networkId ?? null,
      toute,
      arrets,
      perturbations: [...new Set([...toute, ...arrets.keys()])].filter((id) => perturbations.has(id)),
    });
  }
  const maj = Date.parse(body?.lastUpdatedDate ?? '');
  return { majLe: Number.isFinite(maj) ? maj : null, perturbations, lignes };
}

/** En cours à `maintenant`, ou le début de sa prochaine période (dans la semaine), ou rien. */
function moment(p, maintenant) {
  const enCours = p.periodes.find((x) => x.debut <= maintenant && maintenant < x.fin);
  if (enCours) return { enCours: true, periode: enCours };
  const prochaine = p.periodes.find((x) => x.debut > maintenant);
  if (prochaine && prochaine.debut - maintenant <= A_VENIR) return { enCours: false, periode: prochaine };
  return null;
}

/** L'état d'une ligne maintenant : interrompue ou perturbée (toute la ligne), arrêts non desservis, à venir. */
export function etatLigne(ligne, perturbations, maintenant, couleur = null) {
  let niveau = 'normal', titre = null, pire = -1, partiel = false, enCours = 0, aVenir = 0, infos = 0;
  for (const id of ligne.perturbations) {
    const p = perturbations.get(id);
    const m = moment(p, maintenant);
    if (!m) continue;
    if (p.niveau === 'info') {
      if (m.enCours) infos += 1;
      continue;
    }
    if (!m.enCours) {
      aVenir += 1;
      continue;
    }
    enCours += 1;
    if (ligne.toute.has(id)) {
      if (GRAVITE[p.niveau] > pire) {
        pire = GRAVITE[p.niveau];
        niveau = p.niveau;
        titre = titreCourt(p.titre);
      }
    } else {
      partiel = true;
      if (pire < 0 && !titre) titre = titreCourt(p.titre);
    }
  }
  return {
    id: ligne.id, code: ligne.code, mode: ligne.mode, modeName: NOMS_MODES[ligne.mode],
    color: couleur?.color ?? null, textColor: couleur?.textColor ?? null,
    level: niveau, partial: partiel, title: titre, active: enCours, upcoming: aVenir, infos,
  };
}

/** Toutes les perturbations d'une ligne : en cours (les plus graves d'abord), puis à venir, puis les informations. */
export function detailLigne(ligne, perturbations, maintenant) {
  const liste = [];
  for (const id of ligne.perturbations) {
    const p = perturbations.get(id);
    const m = moment(p, maintenant);
    if (!m) continue;
    const prochaines = p.periodes.filter((x) => x.fin > maintenant).slice(0, 8);
    liste.push({
      id: p.id,
      level: p.niveau,
      cause: p.cause,
      title: titreCourt(p.titre),
      fullTitle: p.titre,
      summary: p.resume,
      message: p.message,
      active: m.enCours,
      wholeLine: ligne.toute.has(id),
      stops: (ligne.arrets.get(id) ?? []).slice(0, 40),
      periods: prochaines.map((x) => ({ begin: iso(x.debut), end: iso(x.fin) })),
      periodCount: p.periodes.filter((x) => x.fin > maintenant).length,
      updatedAt: iso(p.majLe),
      news: p.actualite,
      tri: [m.enCours ? 0 : 1, p.niveau === 'info' ? 1 : 0, -GRAVITE[p.niveau], m.enCours ? -(p.majLe ?? 0) : m.periode.debut],
    });
  }
  liste.sort((a, b) => {
    for (let i = 0; i < a.tri.length; i++) if (a.tri[i] !== b.tri[i]) return a.tri[i] - b.tri[i];
    return 0;
  });
  return liste.map(({ tri, ...reste }) => reste);
}

/** L'info trafic, relue toutes les 2 minutes ; gardée telle quelle si PRIM ne répond pas. */
export class InfoTrafic {
  constructor({ apiKey, fetch = globalThis.fetch, now = () => Date.now(), log = () => {}, interval = 120_000, couleurs = () => null }) {
    this.apiKey = apiKey;
    this.fetch = fetch;
    this.now = now;
    this.log = log;
    this.interval = interval;
    this.couleurs = couleurs;
    this.donnees = null;
    this.luLe = 0;
    this.derniereErreur = 0;
    this.minuteur = null;
  }

  get pret() {
    return this.donnees !== null;
  }

  start() {
    this.refresh();
    this.minuteur = setInterval(() => this.refresh(), this.interval);
    this.minuteur.unref?.();
  }

  stop() {
    clearInterval(this.minuteur);
  }

  /** Remplace les données d'un coup (tests, ou une réponse déjà lue). */
  charger(body) {
    this.donnees = lireInfoTrafic(body);
    this.luLe = this.now();
  }

  async refresh() {
    try {
      const reponse = await this.fetch(ADRESSE, {
        headers: { apikey: this.apiKey, accept: 'application/json' },
        signal: AbortSignal.timeout(60_000),
      });
      if (!reponse.ok) throw new Error(`HTTP ${reponse.status}`);
      const premiere = !this.donnees;
      this.charger(await reponse.json());
      if (premiere) this.log(`info trafic : ${this.donnees.perturbations.size} perturbations sur ${this.donnees.lignes.size} lignes`);
    } catch (error) {
      // Une erreur toutes les 10 minutes au plus dans le journal ; l'info d'avant sert encore.
      if (this.now() - this.derniereErreur > 600_000) {
        this.derniereErreur = this.now();
        this.log(`info trafic : PRIM ne répond pas (${error.message})`);
      }
    }
  }

  /** Les lignes qui ont quelque chose à signaler (en cours, à venir dans la semaine, ou une information). */
  resume() {
    const maintenant = this.now();
    const { perturbations, lignes, majLe } = this.donnees;
    const liste = [...lignes.values()]
      .map((ligne) => etatLigne(ligne, perturbations, maintenant, this.couleurs(ligne.id)))
      .filter((e) => e.active || e.upcoming || e.infos);
    return { updatedAt: iso(majLe ?? this.luLe), lines: liste };
  }

  /** Le détail d'une ligne (vide si rien ne la concerne). */
  ligne(id) {
    const maintenant = this.now();
    const ligne = this.donnees.lignes.get(id);
    const majLe = iso(this.donnees.majLe ?? this.luLe);
    if (!ligne) return { updatedAt: majLe, line: null, disruptions: [] };
    return {
      updatedAt: majLe,
      line: etatLigne(ligne, this.donnees.perturbations, maintenant, this.couleurs(ligne.id)),
      disruptions: detailLigne(ligne, this.donnees.perturbations, maintenant),
    };
  }

  /**
   * Pour les alertes du serveur : la ligne au format de prim.js (perturbations de toute la ligne seulement : un arrêt
   * fermé ne prévient pas toute la ligne), ou null si l'info trafic ne la connaît pas.
   */
  entree(id) {
    if (!this.donnees) return null;
    const ligne = this.donnees.lignes.get(id);
    if (!ligne) return null;
    const couleur = this.couleurs(id);
    return {
      key: id,
      line: { id, code: ligne.code, mode: ligne.mode, modeName: NOMS_MODES[ligne.mode], colorHex: couleur?.color ?? '8A93A3', textColorHex: couleur?.textColor ?? 'FFFFFF', direction: '' },
      disruptions: [...ligne.toute].map((pid) => this.donnees.perturbations.get(pid)).filter(Boolean).map((p) => ({
        id: p.id,
        status: null,
        effect: null,
        level: p.niveau === 'info' ? 'normal' : p.niveau,
        title: p.titre,
        text: [p.cause === 'works' ? 'travaux' : p.cause, p.message].filter(Boolean).join(' · '),
        periods: p.periodes.map((x) => ({ begin: x.debut, end: x.fin })),
      })),
    };
  }
}
