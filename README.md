# Mon Réseau IDF

Application iOS indépendante de guidage dans les transports d'Île-de-France, développée par **N0thyTV**. (Le code garde son nom de travail, « Ligne » : cible Xcode, schéma, identifiant de bundle.)

Suivi de trajet en Île-de-France, façon GPS, avec les données temps réel d'Île-de-France Mobilités (API PRIM).

- **Recherche** : départ (votre position ou un lieu), arrivée, heure, option « sans escaliers ».
- **Itinéraires** : durée, heure d'arrivée, enchaînement des lignes aux couleurs officielles, prochain départ, prix, rappel « Pars maintenant ».
- **Guidage** : carte sombre, point bleu GPS précis (ou position estimée sous terre), arrêts restants, consigne en grand, déplacement fluide. La croix réduit le guidage : le trajet continue et une barre en bas de l'écran permet d'y revenir.
- **Annonces vocales** (activables, bouton haut-parleur sur la carte et dans Réglages) : ligne et quai à prendre, rame qui arrive, arrêts avant la descente, retards, info trafic. La musique baisse le temps de l'annonce ; rien pendant un appel.
- **Quai animé sur la carte** : le quai dessiné le long de la voie, à l'échelle, et la rame qui y entre en freinant, ouvre ses portes puis repart.
- **Secours** : boutons « Je suis dans le RER B » et « Je suis descendu » si la détection se trompe.
- **Sous terre** : les capteurs de l'iPhone (accéléromètre, gyroscope, podomètre) sentent la rame s'arrêter à quai et repartir, comptent les stations et voient qu'on descend (voir plus bas).
- **Quai** : repère du quai sur la carte, distance et flèche vers lui ; « Quai direction … », et pour les RER/trains la mission et la voie quand PRIM l'annonce.
- **Temps réel** : retards suivis pendant le trajet ; correspondance ratée ou ligne interrompue → nouvel itinéraire proposé.
- **Alertes** : « Prochain arrêt : … » avant la descente, même écran verrouillé.
- **Partage** : SMS avec un lien vers une page web qui suit le trajet en direct, sur n'importe quel téléphone.
- **Écran verrouillé et Dynamic Island** : Live Activity qui avance toute seule.
- **Arrière-plan** : le guidage continue écran verrouillé ou dans une autre app (GPS, capteurs, temps réel, annonces vocales, alertes, Live Activity), au ralenti pour la batterie ; tout est remis à jour au retour dans l'app. Avec la localisation « Toujours » (Réglages), iOS relance l'app et le trajet reprend s'il a dû la fermer en route.
- **Trafic** : état des lignes de métro et de RER.
- **Mode démo** : sans accès PRIM configuré, l'app rejoue un vrai trajet enregistré (Oberkampf → La Défense), en accéléré ×8.

## Android

Le [comparatif iPhone et Android](android/PARITE.md) décrit les fonctions disponibles, leur emplacement et les écarts entre les plateformes.

L’app native Kotlin et Jetpack Compose fonctionne à partir d’Android 8. Elle reprend la recherche, les itinéraires, la carte, le guidage vocal et en arrière-plan, les capteurs, le partage, le trafic, l’historique et le Pass. Dans **Réglages › Autorisations**, le détecteur de pas aide à reconnaître la descente lorsque le téléphone le permet.

- Depuis `android`, avec un JDK 17 et le SDK Android 36, exécutez `./gradlew :core:test :app:lintDebug :app:assembleDebug` ou `.\gradlew.bat` avec les mêmes arguments sous Windows. Sans configuration, le mode démo utilise les données de démonstration communes aux deux apps.
- Le travail **CI › pass_reseau › apk_prive** compile la variante `prive` avec le relais, les comptes et Mapbox, sans déploiement. Renseignez **cle** avec une clé publique RSA au format PEM encodée en base64. Le seul artefact contient le paquet chiffré, sa clé enveloppée et son empreinte. Déchiffrez localement et vérifiez l’empreinte avant de signer le paquet avec `apksigner`. Gardez la même clé de signature hors du dépôt pour les mises à jour.
- La variante privée débloque le Pass uniquement sur l’appareil, sans achat, sans renouvellement et sans accorder de droits propriétaire. Ne diffusez pas ce paquet publiquement. Aucun achat Google Play n’est configuré.
- Dans **Profil**, choisissez **Afficher mon code** puis **Profil › Jumeler un Android** sur l’iPhone connecté. Saisissez les huit chiffres sur l’iPhone et confirmez si les six chiffres de contrôle concordent. Les deux écrans doivent rester ouverts pendant le jumelage. Les lieux, favoris et trajets du compte sont synchronisés, les validations Navigo se synchronisent dans les deux sens et peuvent aussi être saisies sur Android. Le profil invité reste séparé. Pour révoquer les sessions Android, utilisez le même menu sur l’iPhone.

- Dans l’APK privé, **Réglages › Mises à jour** propose le téléchargement automatique et, à partir d’Android 12, l’installation automatique sur autorisation. Le [canal privé](server/README.md#canal-privé-de-mise-à-jour-android) doit être actif et le téléphone jumelé à un compte autorisé. Aucun guidage ne doit être en cours pour installer une version.

## Compte et profil (serveur Hetzner)

« Se connecter avec Apple » (Profil, en haut à droite de l'accueil) sauvegarde sur un serveur à vous les lieux
(maison, travail, favoris), les réglages, l'historique des trajets et des validations Navigo, et en tire les
**habitudes** : trajets fréquents et heure habituelle de départ, lignes les plus prises, bilan des derniers mois.
Sans compte, tout reste sur l'iPhone comme avant. Le serveur (Node.js + SQLite, HTTPS par Caddy) est dans
[`server/`](server/README.md), avec le pas-à-pas d'installation sur Hetzner : une clé SSH donnée à Hetzner et à GitHub
(secrets `HETZNER_HOST` et `HETZNER_SSH_KEY`), puis le workflow **Serveur** installe tout et le workflow TestFlight
relie l'app au serveur, sans nom de domaine à acheter (`<adresse>.sslip.io`).

## Site web

La même app, dans le navigateur, à l'adresse du serveur (`https://<adresse>.sslip.io`), sur téléphone comme
sur ordinateur, et installable sur l'écran d'accueil :

- **Itinéraires** : recherche de gares, d'arrêts et d'adresses, départ maintenant ou à une heure choisie, « sans escaliers ».
- **Détail** : chaque ligne aux couleurs officielles, voie et mission des RER et trains (SIRI), arrêts, marche pas à pas.
- **Guidage** : bandeau « Descendez à … dans 3 arrêts », carte qui suit la rame le long de la vraie voie, point bleu
  du GPS, quai dessiné à la longueur des rames, retards appliqués en temps réel, nouvel itinéraire si une
  correspondance saute ou si le train part sans vous, détection du train dans lequel on est déjà, annonces
  vocales, écran gardé allumé, reprise du trajet après un rechargement, partage en direct par SMS.
- **Départs** d'une gare en temps réel, **info trafic** (métro, RER, Transilien, tram), **démo** sans accès PRIM.

Le navigateur n'a ni clé PRIM ni jeton : l'API du site (`/api/…`, dans `server/src/web.js`) passe par le relais du
serveur (même cache, même quota que l'app iPhone) et renvoie des données déjà nettoyées avec les mêmes règles
que LigneCore (`server/src/navitia.js`, testé avec les mêmes réponses PRIM enregistrées). Le guidage est porté en
TypeScript dans `web/src/lib` (mêmes cas de test que LigneCore). Un budget de requêtes PRIM par jour
(variable GitHub `WEB_PRIM_BUDGET`, 500 par défaut) garde le reste du quota pour l'app iPhone.

```sh
cd web && npm ci
npm run dev       # le site sur http://localhost:5173 (API : le serveur local, port 8080)
npm test          # tests du guidage
npm run build     # construit le site dans server/public, servi par le serveur
```

Le workflow **Serveur** construit le site et le met en ligne avec le serveur.

## Organisation

| Dossier | Contenu |
| --- | --- |
| `Ligne/` | L'app SwiftUI (iOS 17+) |
| `LigneWidgets/` | La Live Activity (écran verrouillé, Dynamic Island) |
| `Shared/` | Code commun à l'app et au widget |
| `Packages/LigneCore/` | Le cœur testable : modèles, client PRIM, suivi de trajet, formats français |
| `web/` | Le site web (Svelte, TypeScript, carte MapLibre), construit dans `server/public` |
| `server/` | Le serveur Hetzner : comptes, relais PRIM, partage de trajet, API et fichiers du site |
| `proxy/` | Le relais Cloudflare Worker qui garde la clé PRIM secrète |
| `Config/` | Réglages de build (identifiants, adresse du relais) |
| `.github/workflows/` | Tests automatiques et envoi sur TestFlight |

Le projet Xcode n'est pas dans git : il est généré par [XcodeGen](https://github.com/yonaskolb/XcodeGen) à partir de `project.yml`.

## Mise en route : TestFlight en 3 étapes

### 1. Clé API App Store Connect (2 minutes)

[appstoreconnect.apple.com](https://appstoreconnect.apple.com) › Utilisateurs et accès › Intégrations › App Store Connect API › Clés d'équipe › « + ». Rôle **Admin** (nécessaire pour déclarer les identifiants et gérer la signature dans le cloud). Notez le **Key ID** et l'**Issuer ID**, téléchargez le fichier `.p8` (une seule fois possible).

### 2. Secrets GitHub (2 minutes)

Dans le dépôt : Settings › Secrets and variables › Actions › onglet **Secrets** › New repository secret.

| Nom | Contenu |
| --- | --- |
| `ASC_KEY_ID` | le Key ID |
| `ASC_ISSUER_ID` | l'Issuer ID |
| `ASC_KEY_P8` | tout le contenu du fichier `.p8`, collé tel quel (lignes `BEGIN`/`END PRIVATE KEY` comprises) |
| `PRIM_API_KEY` | facultatif : votre clé PRIM, pour les vraies données (voir plus bas) |

### 3. Lancer l'envoi

Onglet **Actions** › **TestFlight** › **Run workflow**. Le workflow :

1. retrouve votre Team ID et déclare chez Apple les identifiants `com.anthoff.ligne` et `com.anthoff.ligne.widgets` ;
2. s'arrête la première fois avec un message si la fiche de l'app n'existe pas : créez-la dans App Store Connect › Apps › « + » › Nouvelle app (iOS, nom au choix, identifiant `com.anthoff.ligne` dans la liste, SKU au choix), puis relancez ;
3. compile, signe et envoie l'app ;
4. crée le groupe de test interne « Équipe Ligne », qui reçoit chaque nouveau build, et y ajoute le titulaire du compte.

Après le traitement par Apple (souvent 10 à 30 minutes), l'invitation arrive par e-mail : installez l'app **TestFlight** sur l'iPhone et acceptez-la. Chaque lancement prend un nouveau numéro de build ; pousser un tag `v1.1` lance aussi l'envoi.

### Deux versions : TestFlight et App Store

Pour une correction limitée à l’iPhone, cochez **app_seule** dans le workflow TestFlight pour garder les services en ligne sans les redéployer. Le workflow vérifie leur disponibilité. Pour l’App Store, il vérifie aussi la version de l’app et du widget, le manifeste de confidentialité et l’absence de clés serveur avant la signature.

Pour vérifier l’interface, lancez la CI avec **visuel**. Le simulateur vérifie le tri, la reprise du guidage et les écrans du Pass avec des données de démonstration. Les captures restent disponibles pendant deux jours, indépendamment de la fiche App Store.

Au lancement, le choix **version** décide de ce qui est fabriqué, à partir du même code :

- **TestFlight (avec les outils de debug)**, par défaut : le journal du trajet (Réglages › Suivi sous terre), le détail du GPS et des capteurs (toucher la pastille de position pendant le guidage) et la section Réglages › Données (source, relais, « Forcer le mode démo »). Les réglages affichent « version de test ».
- **App Store (sans les outils de debug)** : ces outils ne sont pas du tout dans l'app (drapeau de compilation `OUTILS` absent), et le workflow vérifie qu'ils n'y sont pas avant l'envoi. Une fois le build traité par Apple, il est choisi pour la version en préparation dans App Store Connect (ex. 1.0). Cochez **soumettre** pour l'envoyer aussi à Apple pour vérification ; s'il manque quelque chose (confidentialité de l'app, coordonnées pour l'examen…), le résumé du workflow dit quoi et où. Si un envoi attend déjà la vérification, il est retiré puis refait avec le nouveau build.

Le groupe interne reçoit aussi les builds App Store. Après un envoi App Store, la mise à jour automatique de TestFlight peut donc remplacer la bêta avec outils. Pour les essais de terrain, choisissez la dernière « version de test » dans **TestFlight › Builds précédents** ou envoyez un nouveau build **TestFlight** avec **app_seule**. Ce dernier réutilise le groupe interne et laisse la fiche publique intacte. La vérification avant signature impose la présence des six outils dans la bêta et leur absence dans la version App Store. Les archives avec outils sont réservées au test interne.

Pour envoyer à Apple la version App Store déjà prête, sans nouveau build : **app** décoché, **version** App Store, **soumettre** coché.

**Variables facultatives** (onglet Variables) : `LIGNE_BUNDLE_ID` pour un autre identifiant, `LIGNE_TEAM_ID` si le Team ID n'est pas retrouvé, `TESTER_EMAIL` pour inviter une autre adresse que celle du titulaire.

### Pass Réseau

L’offre est accessible depuis **Réglages** et **Mes trajets**. Le guidage, le temps réel, l’historique, les statistiques habituelles et les outils de diagnostic TestFlight restent gratuits.

- **Bilan** compare les 7, 30 ou 90 derniers jours à la période précédente. Le calcul utilise l’historique local des trajets et validations, sans accéder aux enregistrements techniques. Une correspondance reste rattachée au départ initial. La ponctualité ne tient compte que des arrivées finales renseignées.
- **Style** propose le français fun pour les textes et les annonces, la couleur du ticket et de l’onglet sélectionné, ainsi que 30 icônes. Les cinq motifs sont déclinés en six couleurs. Le retour à l’icône d’origine reste disponible après expiration. iOS garde l’icône choisie jusqu’au prochain changement demandé par la personne.
- **Accès** donne le code du compte connecté. Le code est aussi disponible sous les offres, sans abonnement. Sur le compte propriétaire, **Offrir un Pass** permet de saisir le code du destinataire, de choisir 7, 30, 90 ou 365 jours ou un accès à vie, puis de confirmer. Une nouvelle attribution remplace la durée en cours. **Retirer le Pass** révoque le cadeau uniquement. Le destinataire peut toucher **Actualiser mes accès** sans attendre la prochaine vérification.

- Les abonnements mensuel et annuel appartiennent au même groupe Apple. Leurs identifiants sont l’identifiant de l’app suivi de `.pass.monthly` et `.pass.annual`. StoreKit fournit le prix localisé et confirme l’admissibilité à l’essai avant son affichage. La restauration passe par le compte App Store.
- Dans TestFlight, **Aperçu sans achat** ouvre temporairement les bilans et la personnalisation aux personnes sans Pass. **Quitter l’aperçu** revient aux produits Apple. L’aperçu n’accorde aucun droit propriétaire et disparaît à la fermeture de l’app. Les outils de guidage restent disponibles dans les deux cas.
- Avec un Pass offert, propriétaire ou déjà actif, ouvrez **Réglages › Pass Réseau › Accès** dans TestFlight. La section **Tester les abonnements** affiche les deux formules et désactive le rachat de la formule déjà active. L’accès offert reste inchangé. L’archive App Store exclut cette section et l’aperçu sans achat.
- La CI **visuel** utilise le catalogue local `Config/PassReseau.storekit` sur simulateur. Les archives distribuées excluent ce fichier. Les achats TestFlight utilisent le bac à sable Apple.
- La CI **pass_reseau** en mode **lecture** vérifie les offres sans modification. Le mode **brouillons** crée uniquement les éléments manquants de l’offre française à 2,99 € par mois et 19,99 € par an avec une semaine d’essai. Il refuse de modifier un abonnement soumis ou un prix différent. Il ne soumet rien à Apple et ne publie rien.
- Le mode **captures_pass** photographie les deux formules avec le catalogue de test sur simulateur, sans achat. Après contrôle visuel, les images de démonstration choisies sont rangées dans `store/pass-reseau` sous les noms `mensuel.png` et `annuel.png`. Elles sont distinctes des captures de la fiche publique de l’app.
- Le mode **metadonnees** vérifie les deux brouillons avant de compléter les textes français, notes et captures d’examen manquants. Il conserve les champs déjà renseignés et les conditions commerciales. Il relit ensuite l’état des deux fiches, sans les soumettre.
- Le mode **grille** complète les brouillons avec les 174 tarifs équivalents calculés par Apple pour chaque prix français. Il refuse de remplacer un tarif différent et vérifie que la France reste le seul pays activé. Il ne modifie ni les pays de vente ni les offres d’essai.

### Premier envoi du Pass à Apple

1. Construisez la version **App Store** avec **app_seule** et sans cocher **soumettre**. Attendez la fin du traitement du build.
2. Dans **CI**, sélectionnez **pass_reseau › controle_envoi** et renseignez **version_pass** au format `X.Y.Z-N` avec le numéro de build à la place de N. Ce contrôle en lecture seule vérifie la version choisie et les deux abonnements.
3. Avec l’accord de publication, **soumission_auto** pour cette même version réunit dans un seul dossier l’app, le groupe Pass Réseau et les deux formules. Le script relit les quatre éléments et le mode de publication automatique avant l’envoi à Apple. Il ne retire aucun dossier en examen.
4. Utilisez **controle_envoi** pour relire l’état du dossier et de chaque formule.

## Vraies données PRIM et partage en direct

Trois possibilités, choisies automatiquement à chaque build :

| Réglage | Données | Partage |
| --- | --- | --- |
| rien | démo : un vrai trajet enregistré, rejoué en accéléré | SMS avec un résumé |
| secret `PRIM_API_KEY` | PRIM en direct, la clé est intégrée à l'app (usage personnel) | SMS avec un résumé |
| `PRIM_API_KEY` + `CLOUDFLARE_API_TOKEN` + `CLOUDFLARE_ACCOUNT_ID` | PRIM via le relais, la clé reste sur le serveur | SMS avec un lien de suivi en direct |

### Activer le relais Cloudflare (gratuit, 3 minutes)

1. Créez un compte sur [dash.cloudflare.com](https://dash.cloudflare.com/sign-up).
2. Jeton API : My Profile › API Tokens › Create Token › modèle **Edit Cloudflare Workers** › Continue to summary › Create Token. Copiez-le.
3. Identifiant de compte : page d'accueil du tableau de bord, menu « ⋯ » à côté du nom du compte › Copy account ID (ou dans l'URL : `dash.cloudflare.com/<identifiant>`).
4. Ajoutez les secrets GitHub `CLOUDFLARE_API_TOKEN` et `CLOUDFLARE_ACCOUNT_ID`.
5. Relancez **TestFlight** : le workflow crée le stockage des trajets partagés, choisit l'adresse du relais, le met en ligne avec votre clé PRIM et y branche l'app. Rien d'autre à régler.

Le relais ne laisse passer que les routes utilisées par l'app et met en cache l'état des lignes (2 min) et les recherches de lieux (1 h) pour ménager le quota PRIM (1 000 requêtes par jour par défaut). Les trajets partagés s'effacent tout seuls 24 h après leur dernière mise à jour (6 h après l'arrivée).

### Position et quais

Pendant le guidage, l'app utilise le GPS à la meilleure précision et la boussole. Si « Position exacte » est désactivée pour l'app (Réglages iOS › Confidentialité › Service de localisation › Mon Réseau IDF), l'app la demande le temps du trajet ; sinon la position reste estimée. Sous terre, la position vient des horaires en temps réel.

Sous terre, sans GPS, l'app suit la rame avec les capteurs de l'iPhone, comme l'app Transit (« GO Underground ») et la méthode de recherche SubwayPS : une rame qui roule vibre en permanence, à quai ces vibrations retombent presque à zéro. Chaque arrêt est rapproché des horaires (un arrêt trop tôt est un arrêt en pleine voie), la rame est retenue à quai tant qu'elle ne repart pas, et on est « descendu » quand on se met à marcher, rame à quai au bon arrêt. Seuls, les capteurs reconnaissent environ 85 à 90 % des arrêts ; ils sont donc complétés par le temps réel PRIM (notre rame, retrouvée par son identifiant, et plus annoncée une fois arrivée) et par le GPS dès qu'il revient. Toucher la pastille de position affiche le détail (GPS, niveau de vibration, seuil). Le podomètre demande l'accès « Mouvements et forme ».

La voie d'un RER ou d'un train vient de l'API « Prochains passages » (SIRI) de PRIM : elle n'est affichée que si elle correspond au train prévu. Pour le métro et le tram, le quai se repère à la direction.

## Développer sur un Mac

```sh
brew install xcodegen
cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig   # puis remplissez-le
xcodegen generate
open Ligne.xcodeproj
```

Sans `LIGNE_PROXY_HOST`, l'app démarre en mode démo : pratique dans le simulateur.

## Tests

```sh
swift test --package-path Packages/LigneCore   # sur Mac : décodage de vraies réponses PRIM, suivi de trajet, formats
cd proxy && npm test                            # le relais (Node 18+)
```

Le workflow **CI** lance ces tests et compile l'app à chaque push.

## Données

Données : Île-de-France Mobilités, plateforme [PRIM](https://prim.iledefrance-mobilites.fr) (API Navitia « Calculateur IDFM »). Les fichiers de `Packages/LigneCore/Tests/LigneCoreTests/Fixtures` sont de vraies réponses PRIM allégées, enregistrées le 28 novembre 2026.
