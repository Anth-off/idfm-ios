// Politique de confidentialité, servie sur /confidentialite (l'App Store en demande l'adresse).

function escapeHTML(text) {
  return String(text).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
}

export function privacyPage({ contactEmail, developer = 'N0thyTV', appName = 'Mon Réseau IDF' } = {}) {
  const contact = contactEmail
    ? `<a href="mailto:${escapeHTML(contactEmail)}">${escapeHTML(contactEmail)}</a>`
    : 'depuis la fiche de l\'app sur l\'App Store';
  return `<!doctype html>
<html lang="fr">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Confidentialité · ${escapeHTML(appName)}</title>
<style>
  :root { color-scheme: light dark; --bg: #ffffff; --text: #14171c; --muted: #5a6270; --accent: #2f6bff; }
  @media (prefers-color-scheme: dark) { :root { --bg: #0e1116; --text: #f2f4f7; --muted: #a3acb9; --accent: #6f9bff; } }
  body { margin: 0; background: var(--bg); color: var(--text); font: 16px/1.6 -apple-system, system-ui, sans-serif; }
  main { max-width: 680px; margin: 0 auto; padding: 32px 16px 64px; }
  h1 { font-size: 28px; line-height: 1.2; margin: 0 0 4px; }
  h2 { font-size: 18px; margin: 28px 0 6px; }
  p, li { color: var(--muted); }
  a { color: var(--accent); }
</style>
</head>
<body>
<main>
<h1>Confidentialité</h1>
<p>${escapeHTML(appName)}, application indépendante développée par ${escapeHTML(developer)}. Elle n'est ni éditée ni approuvée par Île-de-France Mobilités, la RATP ou la SNCF.</p>

<h2>Sans compte</h2>
<p>Tout reste sur votre iPhone : votre position sert seulement à calculer et suivre vos trajets, et vos trajets, lieux et favoris ne quittent pas l'appareil. Les recherches d'itinéraires passent par la plateforme PRIM d'Île-de-France Mobilités, sans rien qui vous identifie.</p>

<h2>Avec un compte (« Se connecter avec Apple »)</h2>
<p>Pour retrouver votre profil sur vos appareils, le serveur garde :</p>
<ul>
  <li>l'identifiant que fournit Apple pour cette app, et l'adresse e-mail et le nom que vous avez choisi de partager (l'adresse peut être une adresse relais d'Apple) ;</li>
  <li>vos lieux (maison, travail), vos favoris et vos réglages (titre de transport, prénom affiché dans le partage de trajet…) ;</li>
  <li>l'historique de vos trajets (heures, stations de départ et d'arrivée, lignes) et de vos validations Navigo transmises par Raccourcis, d'où sont calculées vos habitudes.</li>
</ul>
<p>Ces données servent uniquement à faire fonctionner votre profil. Elles ne sont ni vendues, ni partagées, ni utilisées pour de la publicité. Le serveur est hébergé dans l'Union européenne (Hetzner). Les historiques de plus d'un an sont effacés par l'app.</p>

<h2>Vos droits</h2>
<p>Vous pouvez supprimer votre compte à tout moment dans l'app (Profil › Supprimer mon compte) : toutes les données du serveur sont effacées immédiatement et l'accès de l'app à votre identifiant Apple est révoqué. Vous pouvez aussi exporter vos données depuis l'app. Pour toute question : ${contact}.</p>
</main>
</body>
</html>`;
}
