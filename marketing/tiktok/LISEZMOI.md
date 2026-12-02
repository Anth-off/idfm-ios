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
