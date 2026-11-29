// Page d'assistance (l'App Store en demande l'adresse) : questions fréquentes et contact.

function escapeHTML(text) {
  return String(text).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
}

const QUESTIONS = [
  ['L\'app est-elle celle d\'Île-de-France Mobilités ?',
    'Non. Mon Réseau IDF est une application indépendante, développée par N0thyTV. Elle utilise les données ouvertes et le temps réel d\'Île-de-France Mobilités (plateforme PRIM), mais n\'est ni éditée ni approuvée par Île-de-France Mobilités, la RATP ou la SNCF.'],
  ['Comment l\'app me suit-elle dans le métro, sans GPS ?',
    'Sous terre, elle combine les horaires en temps réel, les capteurs de l\'iPhone (qui sentent la rame s\'arrêter et repartir) et le Wi-Fi des stations. Si elle se trompe, touchez « Pas à la bonne station ? Je suis à… » dans le panneau du bas.'],
  ['Pourquoi une flèche de localisation pendant un trajet ?',
    'Pendant un trajet guidé, l\'app suit votre position pour vous guider même écran verrouillé. En dehors d\'un trajet, elle lit votre position une seule fois à l\'ouverture. Fermée en la balayant, elle s\'arrête complètement.'],
  ['À quoi sert un compte ?',
    'À retrouver vos lieux, favoris, réglages et trajets sur vos appareils, à recevoir des alertes sur vos trajets habituels, et à signaler un retard pour prévenir les autres voyageurs. Sans compte, tout reste sur votre iPhone.'],
  ['Comment supprimer mon compte ?',
    'Dans l\'app : Profil (en haut à droite de l\'accueil) › Supprimer mon compte. Toutes vos données sont effacées du serveur immédiatement.'],
  ['Les dépenses affichées sont-elles officielles ?',
    'Non, ce sont des estimations d\'après vos trajets et les tarifs 2026. Votre facture ou attestation officielle se trouve dans votre espace personnel Île-de-France Mobilités.'],
];

export function supportPage({ contactEmail, appName = 'Mon Réseau IDF' } = {}) {
  const contact = contactEmail
    ? `Écrivez-nous à <a href="mailto:${escapeHTML(contactEmail)}">${escapeHTML(contactEmail)}</a> : nous répondons en général sous 48 heures.`
    : 'Écrivez-nous depuis la fiche de l\'app sur l\'App Store (lien « Assistance de l\'app »).';
  const faq = QUESTIONS.map(([q, a]) => `<h2>${escapeHTML(q)}</h2><p>${escapeHTML(a)}</p>`).join('\n');
  return `<!doctype html>
<html lang="fr">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Assistance · ${escapeHTML(appName)}</title>
<style>
  :root { color-scheme: light dark; --bg: #ffffff; --text: #14171c; --muted: #5a6270; --accent: #2f6bff; --card: #f3f5f8; }
  @media (prefers-color-scheme: dark) { :root { --bg: #0e1116; --text: #f2f4f7; --muted: #a3acb9; --accent: #6f9bff; --card: #171b23; } }
  body { margin: 0; background: var(--bg); color: var(--text); font: 16px/1.6 -apple-system, system-ui, sans-serif; }
  main { max-width: 680px; margin: 0 auto; padding: 32px 16px 64px; }
  h1 { font-size: 28px; line-height: 1.2; margin: 0 0 8px; }
  h2 { font-size: 17px; margin: 24px 0 4px; }
  p { color: var(--muted); margin: 0; }
  .contact { background: var(--card); border-radius: 16px; padding: 16px; margin: 20px 0 8px; }
  .contact p { color: var(--text); }
  a { color: var(--accent); }
</style>
</head>
<body>
<main>
<h1>Assistance</h1>
<p>${escapeHTML(appName)} : le guidage en temps réel dans les transports d'Île-de-France.</p>
<div class="contact"><p>${contact}</p></div>
${faq}
<h2>Confidentialité</h2>
<p><a href="/confidentialite">Politique de confidentialité</a></p>
</main>
</body>
</html>`;
}
