# Consignes pour les agents (Codex, Claude…) — Mon Réseau IDF

Ce fichier résume le projet, l'infrastructure, les règles et l'état du travail. Lis-le en entier avant toute tâche.
Le détail des fonctions de l'app est dans [README.md](README.md), celui du serveur dans [server/README.md](server/README.md).

## Règles à respecter absolument

1. **Langue** : réponds toujours en français et tutoie l'utilisateur, messages d'avancement compris. Les messages de
   commit, les commentaires du code et les textes de l'app sont en français.
2. **Le dépôt est public** (ses artefacts de CI aussi). Jamais de données brutes, de clé privée ou d'info personnelle
   (gares, heures, positions) dans le dépôt ni dans les journaux de la CI.
   - Les trajets réels de l'utilisateur (arrêts, lignes, dates, heures, coordonnées, adresses, habitudes) ne vont
     jamais dans le code, les commentaires, les tests, les messages de commit ou les journaux. Dans les tests et les
     commentaires : cas génériques (« En bus : … ») et noms fictifs (« Place du Marché », « Bus 27 à 18:05 »).
   - Seuls des extraits anonymes, faits avec la commande `extrait` de `scripts/enregistrements.py`, peuvent entrer
     dans le dépôt (par exemple comme tests).
   - Relis le diff avant chaque commit pour retirer tout nom de lieu, numéro de ligne, date ou coordonnée réels.
3. **Secrets** : jamais de valeur de secret dans le dépôt, un journal, un message de commit ou la conversation. Ne
   demande jamais à l'utilisateur de coller une clé : il saisit lui-même ses secrets dans GitHub (Settings › Secrets
   and variables › Actions). Donne-lui seulement le nom du secret et l'endroit où le mettre.
4. **Adresse du serveur** : ne l'écris jamais dans le dépôt et ne l'affiche jamais dans un journal de CI. Les
   variables GitHub (`vars.*`) ne sont pas masquées dans les journaux, contrairement aux secrets.
5. **Artefacts personnels chiffrés** : tout ce qui est personnel ou contient un jeton (enregistrements de trajets,
   commentaires TestFlight, APK Android qui contient le jeton du relais…) est chiffré avant d'être mis en artefact,
   avec la clé publique RSA passée en entrée `cle` (PEM en base64). Chiffrement : AES-256-CBC (`openssl enc -pbkdf2
   -iter 200000`) avec une clé aléatoire, elle-même chiffrée en RSA-OAEP-SHA256. Modèle : travaux `commentaires` et
   `enregistrements` de `.github/workflows/ci.yml`. La clé privée ne va jamais dans le dépôt.
6. **CI** : ne lance pas le workflow CI sur une branche pendant qu'un autre y tourne déjà : le groupe de concurrence
   `ci-<branche>` (`cancel-in-progress`) annule le premier. Vérifie avec `gh run list --branch <branche>`.
7. **Branches** :
   - Tout le travail est sur `claude/exciting-thompson-nitx9a`. `main` a environ 200 commits de retard.
   - Ne touche pas à `main` et n'ouvre pas de pull request sans demande. Un push sur `main` met en ligne le serveur,
     le site et le relais (voir les workflows plus bas).
8. **Autonomie** :
   - L'utilisateur veut que tu fasses tout de bout en bout : code, tests, CI, envoi sur TestFlight.
   - Ne lui demande que ce qui lui revient : les décisions de goût, la stratégie de branche, les faits incertains et
     les secrets à saisir.
   - Pour un choix de goût (voix, apparence, nom, personnage), montre d'abord 2 ou 3 options courtes et contrastées.
     Ne construis la suite qu'avec celle qu'il choisit.

## Le projet

- **Mon Réseau IDF** (nom de code « Ligne », identifiant `com.anthoff.ligne`) : guidage dans les transports
  d'Île-de-France, façon GPS, avec les données temps réel d'Île-de-France Mobilités (API PRIM, Navitia et SIRI).
- **iPhone** : version 1.3.1 (`MARKETING_VERSION` dans `project.yml`), iOS 17+. Le numéro de build est donné par la
  CI à chaque envoi.
- **Aussi** : un site web (la même app dans le navigateur), un serveur (comptes, relais PRIM, carte en direct, voix…)
  et une app Android native en cours.
- **Langues** : français (base), anglais, espagnol, allemand, italien et « Français fun » (`fr-AQ`, un français
  familier et taquin, parfois un peu insolent, pour les textes et les annonces vocales).
  - Textes : `Ligne/<langue>.lproj/Localizable.strings`. La clé est le texte français.
  - L'app Android réutilise ces mêmes fichiers (copiés à la compilation).

### Organisation du dépôt

| Dossier | Contenu |
| --- | --- |
| `Ligne/` | L'app SwiftUI : `App`, `Home`, `Journeys`, `Guidance`, `Map`, `History`, `Settings`, `Account`, `Community`, `Travel`, `Design` |
| `LigneWidgets/` | Live Activity (écran verrouillé, Dynamic Island) |
| `Shared/` | Code commun à l'app et au widget |
| `Packages/LigneCore/` | Le cœur testable : modèles, client PRIM, suivi de trajet (`TripTracker`), capteurs, textes (`L10n`, `FunFrench`, `VoiceScript`), carte en direct |
| `LigneUITests/` | Tests d'interface (captures App Store) |
| `Config/`, `project.yml` | Réglages de build ; le projet Xcode est généré par XcodeGen (il n'est pas dans git) |
| `server/` | Le serveur (Node.js + SQLite, Docker, Caddy) |
| `proxy/` | Le relais PRIM pour Cloudflare Workers (même code que `server/src/relay`, vérifié par la CI) |
| `web/` | Le site (Svelte, TypeScript, MapLibre), construit dans `server/public` |
| `android/` | L'app Android (Kotlin, Jetpack Compose) : `core` (port de LigneCore) et `app` |
| `scripts/` | Outils Python : App Store Connect (`asc.py`), sondes PRIM, enregistrements, traductions, captures ; tests `test_*.py` |
| `store/` | Fiche App Store (textes, captures choisies) |
| `.claude/` | Crochets et « pont » MCP de Claude Code (à ignorer pour Codex) |

## Infrastructure

Tout se déploie par GitHub Actions : rien ne se tape à la main sur le serveur.

### Workflows (`.github/workflows/`)

- **CI** (`ci.yml`) : sur les pull requests, les pushs sur `main` et à la demande.
  - Par défaut :
    - tests du relais, du serveur et des scripts Python ;
    - site : `check`, tests, construction ;
    - `swift test` de LigneCore et compilation de l'app iOS sur un Mac de GitHub.
  - Entrées à la demande, chacune lance un seul travail :
    - `sonde` (comparaison PRIM), `textes` (export XLIFF), `stats` (chiffres du serveur), `trafic` + `ligne`
      (sonde de l'info trafic) ;
    - `etat` : état de la version App Store et des derniers builds TestFlight, sans rien modifier ;
    - `commentaires` : commentaires TestFlight, chiffrés avec `cle` ;
    - `enregistrements` : trajets enregistrés par la version de test, copiés du serveur, analysés, puis chiffrés
      avec `cle` ;
    - `carte` : photos de la carte au simulateur ;
    - `acces_ssh` : donne un accès SSH au serveur à un agent à partir de sa clé publique. `retirer` enlève les clés
      d'agents, `liste` les montre ;
    - `pont_claude` : le pont MCP ;
    - `mac` : la machine de GitHub à utiliser.
- **TestFlight** (`testflight.yml`), à la demande ou sur un tag `v*`.
  - Il appelle d'abord **Relais PRIM** puis **Serveur** : **chaque envoi TestFlight remet donc aussi en ligne le
    relais et le serveur.**
  - Il compile, signe et envoie ensuite l'app.
  - Entrées :
    - `version` : TestFlight, avec les outils de debug, ou App Store, sans eux ;
    - `soumettre` : envoi à Apple pour vérification ;
    - `app` : décoché, rien n'est construit ;
    - `captures`, `captures_depot` : captures de la fiche App Store ;
    - `mac`.
- **Serveur** (`serveur.yml`) : installe ou met à jour le serveur par SSH et construit le site. Il part sur un push
  sur `main` (`server/**`, `web/**`), à la demande, ou depuis TestFlight.
- **Relais PRIM** (`relais.yml`) : met en ligne le relais Cloudflare (`proxy/`). Il part sur un push sur `main`
  (`proxy/**`), à la demande, ou depuis TestFlight.
- **Invitation TestFlight** (`invitation.yml`) : état des derniers builds et renvoi de l'invitation.

### Serveur (Hetzner)

- **Machine** : un serveur loué chez Hetzner. Son adresse est dans le secret `HETZNER_HOST` : ne l'écris nulle part.
- **Pile** : Docker Compose, avec un service `api` (Node.js + SQLite, `server/src`), un service `caddy` (HTTPS) et
  les données dans le volume `donnees`.
- **Adresse publique** : `LIGNE_ACCOUNT_HOST` (variable GitHub), sinon `<adresse-en-tirets>.sslip.io`.
- **Rôles** :
  - comptes « Se connecter avec Apple », synchronisation, habitudes ;
  - relais PRIM (`src/relay`) ;
  - partage de trajet en direct ;
  - carte en direct : `/v1/vehicles`, `/v1/vehicle`, `/v1/weather` ;
  - info trafic (`/v1/traffic`) ;
  - corrections des voyageurs (`community`) ;
  - notifications APNs (Live Activities) ;
  - enregistrements de trajets (version de test) ;
  - voix (`/v1/voice`, voir plus bas) ;
  - statistiques ;
  - API du site (`/api/…`) ;
  - pont MCP (`/pont/…`).
- **Accès SSH pour un agent** : entrée `acces_ssh` de la CI. Seule la clé publique de l'agent passe par là.

### Services externes

| Service | Pour quoi |
| --- | --- |
| PRIM (Île-de-France Mobilités) | itinéraires, prochains passages, info trafic |
| Cloudflare Workers | le relais PRIM (facultatif : le serveur sait aussi relayer) |
| Mapbox | la carte 3D (jeton public `pk.…`), sur iPhone et Android |
| OpenAI | les voix naturelles en ligne (`gpt-4o-mini-tts`), par le serveur |
| Apple | App Store Connect (clé API), APNs, « Se connecter avec Apple » |

### Secrets et variables GitHub (noms seulement)

- **Secrets** :
  - App Store Connect : `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (ou `ASC_KEY_P8_BASE64`) ;
  - PRIM et relais : `PRIM_API_KEY`, `LIGNE_PROXY_TOKEN`. Sans `LIGNE_PROXY_TOKEN`, le jeton de l'app vaut
    `sha256("ligne-app:" + PRIM_API_KEY)`, 40 premiers caractères ;
  - Cloudflare : `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID` ;
  - serveur : `HETZNER_HOST`, `HETZNER_SSH_KEY`, `HETZNER_USER` ;
  - services : `MAPBOX_ACCESS_TOKEN`, `APNS_KEY_ID`, `APNS_KEY_P8`, `APPLE_SIGNIN_KEY_P8`, `OPENAI_API_KEY` ;
  - pont : `PONT_ROUTINE_TOKEN`.
- **Variables** :
  - adresses : `LIGNE_ACCOUNT_HOST`, `LIGNE_PROXY_HOST` ;
  - identité de l'app : `LIGNE_BUNDLE_ID`, `LIGNE_TEAM_ID`, `LIGNE_APP_NAME` ;
  - clés Apple : `APNS_KEY_ID`, `APPLE_SIGNIN_KEY_ID` ;
  - contacts : `CONTACT_EMAIL`, `TESTER_EMAIL` ;
  - quotas : `VOICE_DAILY_CHARS`, `WEB_PRIM_BUDGET` ;
  - pont : `PONT_ROUTINE_ID`, `PONT_LANCEMENTS_JOUR`, `PONT_LANCEMENTS_HEURE`.

## Compiler et tester

```sh
# Tests sans Mac
cd proxy && npm ci && npm test
cd server && npm ci && npm test
cd web && npm ci && npm run check && npm test && npm run build
python3 scripts/test_enregistrements.py      # et les autres scripts/test_*.py
diff -r proxy/src server/src/relay -x LISEZMOI.md   # les deux relais doivent rester identiques

# iPhone (Mac avec Xcode seulement ; sinon c'est la CI qui compile)
swift test --package-path Packages/LigneCore
brew install xcodegen && cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig && xcodegen generate

# Android (JDK 17, Gradle 8.14, SDK Android 36 ; pas encore de wrapper Gradle)
cd android && gradle :app:assembleDebug
```

Réglages de compilation Android, en variables d'environnement ou en propriétés Gradle :

- `LIGNE_PROXY_HOST`, `LIGNE_PROXY_TOKEN`, `LIGNE_ACCOUNT_HOST`, `LIGNE_MAPBOX_TOKEN`. Vides : mode démo.
- `LIGNE_VERSION_CODE`, `LIGNE_VERSION_NAME`.
- Signature : `LIGNE_KEYSTORE`, `LIGNE_KEYSTORE_PASSWORD`, `LIGNE_KEY_ALIAS`, `LIGNE_KEY_PASSWORD`. Le fichier de
  clés reste toujours hors du dépôt.

## État au 14 décembre 2026

- **iPhone**
  - La 1.3.1 a été envoyée à Apple. Vérifie son statut avec l'entrée `etat` de la CI.
  - Dernier build TestFlight : le 13 décembre, sur le commit `151bb54`. Il contient le français fun, la correction
    « à bord du bus alors qu'on attend à l'arrêt » et les voix naturelles en ligne.
- **Voix**
  - L'app propose « Naturelle · féminine / masculine (en ligne) » par `POST /v1/voice`. Chaque MP3 est gardé sur le
    serveur, avec un plafond par jour (`VOICE_DAILY_CHARS`).
  - Les annonces prévisibles sont préparées au départ du trajet et gardées sur l'iPhone. La voix de l'iPhone prend
    le relais si une phrase n'arrive pas à temps.
  - **Inactive pour l'instant** : le secret `OPENAI_API_KEY` manque, et le dernier envoi TestFlight l'a signalé.
    Pour l'activer, l'utilisateur ajoute ce secret, puis on relance TestFlight, qui remet aussi le serveur en ligne.
  - Demande de l'utilisateur : des voix réalistes disponibles dès l'installation de l'app, ou téléchargeables
    depuis l'app.
    - Apple ne laisse pas une app télécharger ni intégrer ses voix premium.
    - Piste hors ligne : un moteur de voix sur le téléphone, par exemple sherpa-onnx avec des voix Piper ou Kokoro
      téléchargeables dans l'app, la voix en ligne restant au-dessus et la voix du système en secours.
    - Fais choisir les voix à l'utilisateur (règle 8).
- **Android** (`android/`)
  - `core` : port Kotlin de LigneCore. Il compile.
  - `app` : tous les écrans, à savoir l'accueil, la recherche de lieux, les itinéraires, le détail, le guidage
    (service au premier plan, notifications, rappels, voix), le trafic, l'historique et les réglages.
  - La carte en direct est écrite mais **pas encore branchée** (`map/LiveMapStore.kt`, `LiveMapbox.kt`,
    `VehicleCard.kt`, `MapScreen.kt`). Il manque :
    - `AppModel.liveMap`, c'est-à-dire `LiveMapStore(store, vehicleClient)`. Le `vehicleClient` vaut
      `VehicleClient(config.accountURL, config.proxyToken)` hors mode démo, sinon `null`.
    - `MapboxOptions.accessToken = config.mapboxToken` dans `LigneApplication.onCreate`.
  - **Tant que ces deux points ne sont pas faits, `:app` ne compile pas.**
  - SDK Mapbox : `com.mapbox.maps:android-ndk27:11.26.0`, dépôt Maven public, sans jeton secret.
  - Rien n'a encore été essayé sur un vrai téléphone.

## À faire

1. **Android**
   1. Brancher la carte, puis compiler.
   2. Ajouter un wrapper Gradle.
   3. Ajouter un travail de CI (par exemple une entrée `android` dans `ci.yml`). Il compile l'APK de version avec
      les secrets, le chiffre avec `cle` avant l'artefact (l'APK contient le jeton du relais), puis l'APK est remis
      à l'utilisateur.
   4. Signature : un fichier de clés que l'utilisateur garde en secret GitHub, jamais dans le dépôt.
2. **Voix** : `OPENAI_API_KEY` (à saisir par l'utilisateur), puis TestFlight. Ensuite, l'option de voix hors ligne
   téléchargeable.
3. **Question ouverte de confidentialité** : faut-il effacer les anciennes captures et les anciens artefacts de la
   CI et passer le dépôt en privé, ou réécrire l'historique de la branche ? N'en fais rien sans un choix clair de
   l'utilisateur.
4. Porter les tests de LigneCore en Kotlin (`android/core/src/test`).
