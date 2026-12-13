// Les textes que le serveur écrit pour les voyageurs (alertes, plan B), dans la langue de l'app de chacun : l'app
// envoie sa langue avec ses réglages synchronisés (réglage « language »). Le français est la langue de référence ;
// en, es, de et it suivent les traductions de l'app (anglais britannique, tutoiement ailleurs). Les noms d'arrêts et
// les textes d'info trafic d'Île-de-France Mobilités restent tels quels, en français.

export const LANGUAGES = ['fr', 'en', 'es', 'de', 'it'];

/** La langue d'un voyageur (« de », « de-DE », « en_GB »…) ; le français si elle est inconnue. */
export function language(value) {
  const code = String(value ?? '').trim().toLowerCase().slice(0, 2);
  return LANGUAGES.includes(code) ? code : 'fr';
}

const pad = (n) => String(n).padStart(2, '0');

/** Le nom court d'une ligne dans une alerte : « RER C », « Métro 4 » (« Metro 4 » hors du français). */
const MODES = {
  fr: { metro: 'Métro', rer: 'RER', tram: 'Tram', train: 'Ligne', bus: 'Bus', cable: 'Câble' },
  en: { metro: 'Metro', rer: 'RER', tram: 'Tram', train: 'Line', bus: 'Bus', cable: 'Câble' },
  es: { metro: 'Metro', rer: 'RER', tram: 'Tram', train: 'Línea', bus: 'Bus', cable: 'Câble' },
  de: { metro: 'Metro', rer: 'RER', tram: 'Tram', train: 'Linie', bus: 'Bus', cable: 'Câble' },
  it: { metro: 'Metro', rer: 'RER', tram: 'Tram', train: 'Linea', bus: 'Bus', cable: 'Câble' },
};

export function shortLine(line, lang = 'fr') {
  const mode = String(line?.mode ?? '').toLowerCase();
  const names = MODES[language(lang)];
  return `${names[mode] ?? names.train} ${line?.code ?? ''}`.trim();
}

/** Le nom complet d'une ligne (navitia.displayName, en français) dans une autre langue : seul « Métro » change. */
export function lineName(name, lang = 'fr') {
  const text = String(name ?? '');
  return language(lang) === 'fr' ? text : text.replace(/^Métro /, 'Metro ');
}

// L'article devant le nom de ligne d'un signalement, en français : « sur le RER C », « sur la ligne 4 ».
const FRENCH_ARTICLES = { metro: 'la ligne', rer: 'le RER', tram: 'le tram', train: 'la ligne', bus: 'le bus', cable: 'le câble' };

/** « le RER C », « la ligne 4 » : pour les phrases françaises. */
export function frenchLineLabel(line) {
  const mode = String(line?.mode ?? '').toLowerCase();
  return `${FRENCH_ARTICLES[mode] ?? 'la ligne'} ${line?.code ?? ''}`.trim();
}

/**
 * Les phrases, langue par langue. `trip` : « ton trajet de 8 h 10 vers Pontoise » (sans majuscule) ; les fonctions qui
 * le reçoivent le mettent en tête de phrase si besoin.
 */
const TEXTS = {
  fr: {
    clock: (minutes) => `${Math.floor(minutes / 60)} h ${pad(minutes % 60)}`,
    trip: (clock, destination) => `ton trajet de ${clock} vers ${destination}`,
    lineTitle: (line, blocked) => `${line} ${blocked ? 'interrompu' : 'perturbé'}`,
    disrupted: 'Trafic perturbé',
    disruptedShort: 'perturbé',
    advice: (base) => `${base} : pensez à partir plus tôt ou à passer par un autre chemin.`,
    planB: (base, summary) => `${base}. Plan B : ${summary}.`,
    reportTitle: (line) => `${line} : signalé par les voyageurs`,
    report: ({ count, kind, minutes, line, direction }) => {
      const who = count >= 2 ? `${count} voyageurs signalent` : 'Un voyageur signale';
      const what = kind === 'delay' && minutes ? `un retard (~${minutes} min)` : { delay: 'un retard', cancelled: 'un train supprimé', interrupted: 'un trafic interrompu' }[kind];
      return `${who} ${what} sur ${frenchLineLabel(line)}${direction ? ` vers ${direction}` : ''}`;
    },
    ago: (minutes) => `il y a ${minutes} min`,
    departure: (destination, minutes) => `Départ vers ${destination} dans ${minutes} min`,
    lineState: (line, state) => `${line} : ${state}`,
    normal: 'trafic normal',
    works: 'Travaux ce week-end sur vos lignes',
    strikes: 'Grève demain sur vos lignes',
    more: (count) => ` · et ${count} autres`,
    then: ' puis ',
    walk: 'à pied',
    min: 'min',
    arrival: (clock) => `arrivée ${clock}`,
  },
  en: {
    clock: (minutes) => `${Math.floor(minutes / 60)}:${pad(minutes % 60)}`,
    trip: (clock, destination) => `your ${clock} trip to ${destination}`,
    lineTitle: (line, blocked) => (blocked ? `${line}: service suspended` : `${line} disrupted`),
    disrupted: 'Disrupted service',
    disruptedShort: 'disrupted',
    advice: (base) => `${base}: consider leaving earlier or taking another route.`,
    planB: (base, summary) => `${base}. Plan B: ${summary}.`,
    reportTitle: (line) => `${line}: reported by travellers`,
    report: ({ count, kind, minutes, line, direction }) => {
      const who = count >= 2 ? `${count} travellers report` : 'A traveller reports';
      const what = kind === 'delay' && minutes ? `a delay (~${minutes} min)` : { delay: 'a delay', cancelled: 'a cancelled train', interrupted: 'a suspended service' }[kind];
      return `${who} ${what} on ${shortLine(line, 'en')}${direction ? ` towards ${direction}` : ''}`;
    },
    ago: (minutes) => `${minutes} min ago`,
    departure: (destination, minutes) => `Departure to ${destination} in ${minutes} min`,
    lineState: (line, state) => `${line}: ${state}`,
    normal: 'good service',
    works: 'Engineering works on your lines this weekend',
    strikes: 'Strike tomorrow on your lines',
    more: (count) => ` · and ${count} more`,
    then: ' then ',
    walk: 'on foot',
    min: 'min',
    arrival: (clock) => `arriving ${clock}`,
  },
  es: {
    clock: (minutes) => `${Math.floor(minutes / 60)}:${pad(minutes % 60)}`,
    trip: (clock, destination) => `tu trayecto de las ${clock} hacia ${destination}`,
    lineTitle: (line, blocked) => (blocked ? `${line}: servicio interrumpido` : `${line}: incidencias`),
    disrupted: 'Servicio con incidencias',
    disruptedShort: 'con incidencias',
    advice: (base) => `${base}: plantéate salir antes o ir por otro camino.`,
    planB: (base, summary) => `${base}. Plan B: ${summary}.`,
    reportTitle: (line) => `${line}: avisos de viajeros`,
    report: ({ count, kind, minutes, line, direction }) => {
      const who = count >= 2 ? `${count} viajeros avisan de` : 'Un viajero avisa de';
      const what = kind === 'delay' && minutes ? `un retraso (~${minutes} min)` : { delay: 'un retraso', cancelled: 'un tren suprimido', interrupted: 'una interrupción del servicio' }[kind];
      return `${who} ${what} – ${shortLine(line, 'es')}${direction ? ` hacia ${direction}` : ''}`;
    },
    ago: (minutes) => `hace ${minutes} min`,
    departure: (destination, minutes) => `Salida hacia ${destination} en ${minutes} min`,
    lineState: (line, state) => `${line}: ${state}`,
    normal: 'servicio normal',
    works: 'Obras este fin de semana en tus líneas',
    strikes: 'Huelga mañana en tus líneas',
    more: (count) => ` · y ${count} más`,
    then: ' y luego ',
    walk: 'a pie',
    min: 'min',
    arrival: (clock) => `llegada a las ${clock}`,
  },
  de: {
    clock: (minutes) => `${Math.floor(minutes / 60)}:${pad(minutes % 60)}`,
    trip: (clock, destination) => `deine Fahrt um ${clock} nach ${destination}`,
    lineTitle: (line, blocked) => (blocked ? `${line}: Verkehr unterbrochen` : `${line}: Störung`),
    disrupted: 'Verkehr gestört',
    disruptedShort: 'Störung',
    advice: (base) => `${base}: Fahr lieber früher los oder nimm einen anderen Weg.`,
    planB: (base, summary) => `${base}. Plan B: ${summary}.`,
    reportTitle: (line) => `${line}: von Fahrgästen gemeldet`,
    report: ({ count, kind, minutes, line, direction }) => {
      const who = count >= 2 ? `${count} Fahrgäste melden` : 'Ein Fahrgast meldet';
      const what = kind === 'delay' && minutes ? `eine Verspätung (~${minutes} Min.)` : { delay: 'eine Verspätung', cancelled: 'einen Zugausfall', interrupted: 'eine Unterbrechung' }[kind];
      return `${who} ${what} – ${shortLine(line, 'de')}${direction ? ` Richtung ${direction}` : ''}`;
    },
    // Suivi du point de la phrase, qui sert aussi de point d'abréviation : « vor 3 Min. Deine Fahrt… ».
    ago: (minutes) => `vor ${minutes} Min`,
    departure: (destination, minutes) => `Abfahrt nach ${destination} in ${minutes} Min.`,
    lineState: (line, state) => `${line}: ${state}`,
    normal: 'normaler Betrieb',
    works: 'Bauarbeiten am Wochenende auf deinen Linien',
    strikes: 'Streik morgen auf deinen Linien',
    more: (count) => ` · und ${count} weitere`,
    then: ', dann ',
    walk: 'zu Fuß',
    min: 'Min.',
    arrival: (clock) => `Ankunft ${clock}`,
  },
  it: {
    clock: (minutes) => `${Math.floor(minutes / 60)}:${pad(minutes % 60)}`,
    trip: (clock, destination) => `il tuo viaggio delle ${clock} verso ${destination}`,
    lineTitle: (line, blocked) => (blocked ? `${line}: servizio interrotto` : `${line}: traffico perturbato`),
    disrupted: 'Circolazione perturbata',
    disruptedShort: 'perturbata',
    advice: (base) => `${base}: valuta di partire prima o di passare da un'altra parte.`,
    planB: (base, summary) => `${base}. Piano B: ${summary}.`,
    reportTitle: (line) => `${line}: segnalato dai viaggiatori`,
    report: ({ count, kind, minutes, line, direction }) => {
      const who = count >= 2 ? `${count} viaggiatori segnalano` : 'Un viaggiatore segnala';
      const what = kind === 'delay' && minutes ? `un ritardo (~${minutes} min)` : { delay: 'un ritardo', cancelled: 'un treno soppresso', interrupted: 'un servizio interrotto' }[kind];
      return `${who} ${what} – ${shortLine(line, 'it')}${direction ? ` direzione ${direction}` : ''}`;
    },
    ago: (minutes) => `${minutes} min fa`,
    departure: (destination, minutes) => `Partenza verso ${destination} tra ${minutes} min`,
    lineState: (line, state) => `${line}: ${state}`,
    normal: 'circolazione regolare',
    works: 'Lavori questo fine settimana sulle tue linee',
    strikes: 'Sciopero domani sulle tue linee',
    more: (count) => ` · e altre ${count}`,
    then: ' poi ',
    walk: 'a piedi',
    min: 'min',
    arrival: (clock) => `arrivo alle ${clock}`,
  },
};

/** Les phrases d'une langue (le français si elle est inconnue). */
export function texts(lang) {
  return TEXTS[language(lang)];
}

/** Majuscule en tête : « Ton trajet… », « Deine Fahrt… ». */
export function capitalized(text) {
  return text.charAt(0).toUpperCase() + text.slice(1);
}
