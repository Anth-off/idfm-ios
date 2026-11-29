// Annonces vocales du guidage, écrites pour être dites (« 13 h 11 », « le RER B »), courtes comme celles
// d'un GPS (comme VoiceScript côté iPhone), et la voix française du navigateur pour les dire.
import * as F from './format.ts';
import type { BoardingInfo } from './live.ts';
import type { Progress } from './tracker.ts';
import { boardingStop, alightingStop, destination, transitLegs, arrivedLabel, shortDirection, type Journey, type Leg, type Line, type Stop } from './types.ts';

/** « le RER B », « le métro 9 », « le bus 20 », « le tram T3a », « le Transilien L ». */
export function spokenLine(line: Line): string {
  switch (line.mode) {
    case 'metro': return `le métro ${line.code}`;
    case 'rer': return `le RER ${line.code}`;
    case 'tram': return `le ${line.name.replace('Tram', 'tram')}`;
    case 'bus': return /noctilien/i.test(line.modeName) ? `le Noctilien ${line.code}` : `le bus ${line.code}`;
    default: return `le ${line.name}`;
  }
}

const place = (name: string) => F.shortName(name);
const capitalized = (text: string) => text.charAt(0).toUpperCase() + text.slice(1);

function boardingText(leg: Leg, info: BoardingInfo | null): string {
  if (!leg.line) return '';
  let text = `${spokenLine(leg.line)} direction ${place(shortDirection(leg.line.direction))}`;
  if (info?.platform) text += `, voie ${info.platform}`;
  return text;
}

export function start(journey: Journey): string {
  const dest = destination(journey);
  let text = `C'est parti pour ${dest ? place(dest.name) : 'votre destination'}. Arrivée prévue à ${F.spokenTime(journey.arrival)}.`;
  const first = transitLegs(journey)[0];
  const stop = first ? boardingStop(first) : null;
  if (first?.line && stop) text += ` Prenez ${spokenLine(first.line)} à ${place(stop.name)}, départ à ${F.spokenTime(first.departure)}.`;
  return text;
}

/** À chaque nouvelle étape du trajet. */
export function step(p: Progress, journey: Journey, info: BoardingInfo | null, now: number): string | null {
  switch (p.phase) {
    case 'riding': {
      const leg = p.leg;
      const alight = leg ? alightingStop(leg) : null;
      if (!leg?.line || !alight) return null;
      return `Vous êtes dans ${spokenLine(leg.line)}. Descendez à ${place(alight.name)}, dans ${F.spokenStops(p.stopsRemaining ?? 0)}.`;
    }
    case 'walking': {
      if (!p.leg) return null;
      const next = p.nextTransitLeg;
      const stop = next ? boardingStop(next) : null;
      const walk = F.spokenMinutes((p.leg.arrival - now) / 1000);
      if (next && stop) return `Marchez jusqu'à ${place(stop.name)}, ${walk}. Puis ${boardingText(next, info)}.`;
      return `Marchez jusqu'à ${place(p.targetName)}, ${walk}.`;
    }
    case 'transfer': {
      const next = p.nextTransitLeg;
      if (!next) return null;
      return `Correspondance : prenez ${boardingText(next, info)}, départ à ${F.spokenTime(next.departure)}.`;
    }
    case 'waiting': {
      const next = p.nextTransitLeg;
      if (!next?.line) return null;
      const wait = F.spokenMinutes((next.departure - now) / 1000);
      return `Prochain départ : ${spokenLine(next.line)} direction ${place(shortDirection(next.line.direction))}, dans ${wait}${info?.platform ? `, voie ${info.platform}` : ''}.`;
    }
    case 'arrived':
      return arrived(journey);
    default:
      return null;
  }
}

/** La rame s'arrête à une station. */
export function docked(stop: Stop, remaining: number, isAlighting: boolean): string | null {
  if (isAlighting) return `${place(stop.name)}. Descendez ici.`;
  if (remaining > 3) return null;
  return remaining === 1 ? `${place(stop.name)}. Vous descendez au prochain arrêt.` : `${place(stop.name)}. Encore ${F.spokenStops(remaining)}.`;
}

export const nextIsAlighting = (stop: Stop) => `Prochain arrêt : ${place(stop.name)}. Préparez-vous à descendre.`;

export function onPlatform(leg: Leg, now: number): string | null {
  if (!leg.line) return null;
  return `${arrivedLabel(leg.line.mode)}. ${capitalized(spokenLine(leg.line))} direction ${place(shortDirection(leg.line.direction))} part dans ${F.spokenMinutes((leg.departure - now) / 1000)}.`;
}

export const trainArriving = (leg: Leg) => (leg.line ? `${capitalized(spokenLine(leg.line))} arrive. Montez.` : null);

export function arrivalChanged(journey: Journey, delay: number): string {
  const amount = F.spokenMinutes(Math.abs(delay) / 1000);
  return delay > 0
    ? `Retard de ${amount}. Arrivée prévue à ${F.spokenTime(journey.arrival)}.`
    : `Vous avez ${amount} d'avance. Arrivée prévue à ${F.spokenTime(journey.arrival)}.`;
}

export function arrived(journey: Journey): string {
  const dest = destination(journey);
  return `Vous êtes arrivé${dest ? ` à ${place(dest.name)}` : ''}. Bonne journée !`;
}

/** Un message (info trafic, recalcul) dit sans ce qui ne se prononce pas bien. */
export const spoken = (text: string) => text.replaceAll('·', ',').replaceAll('→', 'vers').replaceAll(' : ', '. ');

// --- La voix --------------------------------------------------------------------------------------

export class Voice {
  enabled = false;
  private voice: SpeechSynthesisVoice | null = null;

  constructor() {
    if (typeof speechSynthesis === 'undefined') return;
    const pick = () => {
      const voices = speechSynthesis.getVoices().filter((v) => v.lang?.toLowerCase().startsWith('fr'));
      // Les voix « améliorées » d'iOS et de macOS, puis Google, puis la première voix française.
      this.voice = voices.find((v) => /premium|enhanced|amélior/i.test(v.name))
        ?? voices.find((v) => v.lang === 'fr-FR' && /google|thomas|amélie|audrey|aurélie/i.test(v.name))
        ?? voices.find((v) => v.lang === 'fr-FR') ?? voices[0] ?? null;
    };
    pick();
    speechSynthesis.addEventListener?.('voiceschanged', pick);
  }

  get available() {
    return typeof speechSynthesis !== 'undefined';
  }

  /** À appeler depuis un geste (toucher) : Safari ne parle qu'après un premier son déclenché par l'utilisateur. */
  unlock() {
    if (!this.available) return;
    const u = new SpeechSynthesisUtterance(' ');
    u.volume = 0;
    speechSynthesis.speak(u);
  }

  say(text: string | null, { interrupt = false } = {}) {
    if (!text || !this.enabled || !this.available) return;
    if (interrupt) speechSynthesis.cancel();
    const u = new SpeechSynthesisUtterance(spoken(text));
    u.lang = 'fr-FR';
    if (this.voice) u.voice = this.voice;
    u.rate = 1.02;
    speechSynthesis.speak(u);
  }

  stop() {
    if (this.available) speechSynthesis.cancel();
  }
}
