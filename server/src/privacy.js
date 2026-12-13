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
<p>Vos trajets, lieux et favoris restent sur votre iPhone, et votre position sert à calculer et suivre vos trajets sur l'appareil. Les recherches d'itinéraires et les horaires passent par la plateforme PRIM d'Île-de-France Mobilités, sans rien qui vous identifie. La carte en temps réel n'envoie au serveur que la zone affichée et les modes choisis.</p>

<h2>Fond de carte (Mapbox)</h2>
<p>Sur l'onglet Carte, le fond de carte en relief (rues, bâtiments, arbres) vient de Mapbox. Pour l'afficher, l'iPhone télécharge auprès de Mapbox les morceaux de carte de la zone regardée : Mapbox reçoit donc, comme tout service de cartes, l'adresse IP de l'iPhone, la zone affichée et des informations techniques (modèle, version d'iOS). L'app désactive les statistiques d'usage de Mapbox (« Mapbox Telemetry ») et ne lui transmet ni votre compte ni vos trajets. <a href="https://www.mapbox.com/legal/privacy">Politique de confidentialité de Mapbox</a>.</p>

<h2>Météo sur la carte</h2>
<p>La pluie, la neige ou la brume de la carte, c'est le temps qu'il fait à Paris, demandé à Open-Meteo par notre serveur pour tous les utilisateurs : l'app n'envoie pas sa position pour cela.</p>

<h2>Annonces vocales (voix naturelles)</h2>
<p>Pendant un trajet guidé, les annonces vocales peuvent être dites par une voix naturelle générée en ligne. L'app envoie alors à notre serveur le texte de chaque annonce (noms d'arrêts et de lignes, horaires, consigne), sa langue et la voix choisie, sans votre compte, sans votre position ni identifiant de l'iPhone ; les annonces du trajet sont préparées au départ. Notre serveur fait dire ce texte par OpenAI (États-Unis), qui ne s'en sert pas pour entraîner ses modèles et le garde au plus 30 jours pour lutter contre les abus, puis garde le fichier audio pour le réutiliser (une même phrase sert à tous). L'iPhone garde aussi ces fichiers, pour redire une annonce sans réseau. En choisissant une voix de l'iPhone (Réglages › Guidage vocal › Voix), rien n'est envoyé : les annonces sont dites par l'iPhone. <a href="https://openai.com/policies/privacy-policy">Politique de confidentialité d'OpenAI</a>.</p>

<h2>Suivre un véhicule sur l'écran verrouillé</h2>
<p>Quand vous suivez un véhicule depuis sa fiche, l'app envoie à notre serveur le numéro de ce véhicule et le jeton qu'Apple fournit pour mettre à jour l'écran verrouillé. Le serveur s'en sert pour envoyer, par les notifications d'Apple, le prochain arrêt, l'heure et le retard, puis l'oublie au terminus, quand vous arrêtez le suivi, ou au bout de 3 heures. Ce jeton n'est relié ni à votre compte ni à votre position, et il n'est jamais écrit sur disque.</p>

<h2>Partage à bord (activé par défaut, désactivable)</h2>
<p>Pendant un trajet guidé, quand le GPS capte (bus, tram, RER ou train en surface), l'app peut envoyer la position du véhicule où vous êtes : sa ligne, sa direction, son numéro de train et quelques positions GPS. Rien ne vous identifie : ni votre compte, ni un identifiant de l'iPhone, seulement un numéro tiré au hasard pour chaque section du trajet. Le serveur s'en sert pour placer ce véhicule à sa vraie position sur la carte et corriger ses horaires pour tous les voyageurs. Ces positions restent en mémoire au plus 10 minutes ; elles ne sont jamais écrites sur disque ni dans les journaux du serveur. Rien n'est envoyé hors d'un trajet guidé. Ce partage est activé par défaut : la première fois à bord, l'app vous le dit, avec un bouton « Ne pas partager » ; vous pouvez le désactiver à tout moment dans Réglages › Aider les autres voyageurs.</p>

<h2>Affluence à bord</h2>
<p>Pendant un trajet guidé, l'app peut vous demander s'il y a du monde à bord (places assises, debout, bondé). Si vous répondez, le serveur reçoit votre réponse avec la ligne, l'arrêt de descente et l'heure d'arrivée prévue (pour retrouver le véhicule), sans position ni identifiant ; elle est affichée un quart d'heure à ceux qui attendent ce véhicule, puis oubliée.</p>

<h2>Partage de trajet avec un proche</h2>
<p>Quand vous partagez un trajet, l'état de ce trajet (lignes, heures, position estimée ou GPS, heure d'arrivée) est publié sur une page de suivi que seules les personnes ayant le lien peuvent voir. Le lien expire de lui-même après le trajet.</p>

<h2>Statistiques d'utilisation (anonymes)</h2>
<p>Pour savoir combien de personnes utilisent l'app et ce qui leur sert, l'app envoie au serveur des statistiques anonymes : sa première ouverture, la durée de chaque utilisation, les écrans consultés et les fonctions utilisées (par exemple « carte », « recherche », « guidage »), avec la version de l'app et sa langue. Elles sont rattachées à un numéro tiré au hasard à l'installation, renouvelé tous les 13 mois, jamais relié à votre compte : ni position, ni adresse recherchée, ni adresse IP. Elles ne servent qu'à des chiffres d'ensemble pour l'éditeur de l'app, ne sont jamais partagées ni utilisées pour de la publicité, et sont effacées au bout de 13 mois. Vous pouvez les refuser à tout moment dans Réglages › Statistiques d'utilisation : tout ce qui vient de votre iPhone est alors effacé.</p>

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
