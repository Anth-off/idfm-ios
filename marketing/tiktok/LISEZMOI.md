# Pub TikTok

Une vidéo verticale de 22,5 s (1080 × 1920, 30 images par seconde), faite à partir des vraies captures de l'app :

1. **Accroche** : « Châtelet, 18 h. Tu sais même pas quel quai prendre ? », sur un plan animé aux couleurs des lignes.
2. **Guidage** : « Il te guide comme un GPS » (consigne du guidage).
3. **Sous terre** : « Même sous terre, sans GPS » (zoom sur la rame suivie).
4. **Itinéraires** : « Le trajet le plus rapide, en direct ».
5. **Quand ça galère** : plan B, métros en direct sur la carte, dernier train, alerte 3117.
6. **Budget** : « Ton budget Navigo et tes stats ».
7. **Fin** : l'icône, « Gratuit sur l'App Store », « Cherche « Mon Réseau IDF » ».

La vidéo n'a pas de musique : on l'ajoute dans TikTok (voir plus bas).

**Version courte (13 s, `VERSION_PUB=courte`)**, faite après les premiers chiffres de la promotion (seuls 7,5 % des
gens regardaient plus de 2 secondes : la première image de la version longue est noire, et l'app n'arrive qu'à
3 s) : l'app et l'accroche « Si tu prends le métro à Paris, regarde ça 👀 » sont à l'écran dès la première image,
puis guidage, sous terre, les plus (carte en direct, plan B, dernier train) et « Appuie sur « Télécharger » 👇 ».

## Version avec voix off (décembre 2026)

Après la promotion de la version courte (4 817 vues pour 10 € ; 17,4 % regardent 2 s, 5,7 % 6 s, 1,4 % jusqu'au
bout ; 31 clics sur « Télécharger », 0,32 € le clic), une version **parlée** : sur TikTok, une vidéo muette avec du
texte à lire se fait passer. Deux variantes à mettre en concurrence (A/B) :

- **femme** (16 s, voix Adina) : « Arrête de te perdre dans le métro ! Cette appli te dit quel quai prendre, et
  exactement où descendre. Même sous terre, sans GPS. Ton RER a du retard ? Elle te trouve un plan B. Mon Réseau IDF :
  c'est gratuit, télécharge-la ! »
- **homme** (12,4 s, voix Corentin) : « Si tu prends le métro à Paris, il te faut cette appli. Elle te guide jusqu'au
  bon quai, arrêt par arrêt, même sous terre. Ton RER a du retard ? Elle te trouve un plan B. Mon Réseau IDF : c'est
  gratuit, télécharge-la ! »

Ce qui change : la voix dès la première image, la phrase d'accroche entière à l'écran dès la première image, les
sous-titres allumés mot à mot sur la voix (le mot dit en jaune), une coupe à chaque phrase (calée sur l'heure du mot),
des bruitages (glissement, pop, notification, carillon) et une musique en fond, baissée quand la voix parle. Le son est
mis au niveau de TikTok (-14 LUFS) : **ne pas ajouter de musique dans TikTok**.

Les textes et les voix sont dans `textes-voix.json` ; `voix.mjs` les fait dire par ElevenLabs (voix/*.mp3 et l'heure
de chaque mot dans voix/*.json) et fabrique les bruitages (sons/*.mp3, la musique aussi vient d'ElevenLabs) ;
`pub-voix.html` (les plans de chaque variante : tableau `PLANS`) et `rendre-voix.js` font la vidéo :

```sh
ELEVENLABS_API_KEY=… node marketing/tiktok/voix.mjs          # seulement pour changer un texte ou une voix
node marketing/tiktok/rendre-voix.js femme DOSSIER_DES_CAPTURES Ligne/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png pub-femme.mp4
node marketing/tiktok/rendre-voix.js homme DOSSIER_DES_CAPTURES Ligne/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png pub-homme.mp4
```

## Refaire la vidéo

Les textes, les durées et les zooms sont dans `pub.html` (tableau `SCENES`). Il faut les captures du test des captures
de l'App Store (artefact `captures-app-store` du workflow TestFlight, lancé avec « captures » coché), puis :

```sh
node marketing/tiktok/rendre.js DOSSIER_DES_CAPTURES Ligne/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png pub.mp4
VERSION_PUB=courte node marketing/tiktok/rendre.js DOSSIER_DES_CAPTURES Ligne/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png pub-courte.mp4
# aperçus PNG à quelques instants, pour régler sans tout refaire :
node marketing/tiktok/rendre.js DOSSIER_DES_CAPTURES Ligne/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png apercus --images 1.5,4.5,8
```

Il faut Node avec Playwright (Chromium) et ffmpeg. Les captures montrent l'app en démo : les zooms évitent les
mentions « Démo ».

## Publier

**Texte de la publication :**

> Fini de galérer dans le métro 😮‍💨 Mon Réseau IDF te guide jusqu'au quai, arrêt par arrêt, même sous terre. Gratuit sur l'App Store 📲
>
> #paris #metroparis #rer #iledefrance #navigo #transport #iphone #appli

**Son** : dans l'éditeur de TikTok, choisis un son de la **bibliothèque de musique commerciale** (les sons tendance
ne sont pas autorisés dans une publicité). La « synthèse vocale » de TikTok peut aussi lire les textes.

**Lien** : https://apps.apple.com/fr/app/id6840288924

**Booster la vidéo** :

- Simple : sous la vidéo publiée, **Promouvoir** › objectif « Plus de visites du site web » (compte professionnel,
  gratuit) › le lien de l'App Store. Commencer petit, quelques jours, et garder ce qui marche.
- Pour ne viser que l'Île-de-France : **TikTok Ads Manager** (ads.tiktok.com), objectif « Trafic » vers le lien de
  l'App Store, zone Île-de-France.

L'app est indépendante : pas de logo ni de nom de la RATP, de la SNCF ou d'Île-de-France Mobilités dans la pub.
