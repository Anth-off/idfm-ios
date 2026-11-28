# Ligne

Suivi de trajet en Île-de-France, façon GPS, avec les données temps réel d'Île-de-France Mobilités (API PRIM).

- **Recherche** : départ (votre position ou un lieu), arrivée, heure, option « sans escaliers ».
- **Itinéraires** : durée, heure d'arrivée, enchaînement des lignes aux couleurs officielles, prochain départ, prix.
- **Guidage** : carte sombre, position estimée en temps réel (même sous terre, d'après les horaires), arrêts restants, consigne en grand.
- **Correspondance** : étapes à pied et prochains passages en direct, avec le train que vous aurez à temps.
- **Écran verrouillé et Dynamic Island** : Live Activity qui avance toute seule.
- **Trafic** : état des lignes de métro et de RER.
- **Mode démo** : sans relais configuré, l'app rejoue un vrai trajet enregistré (Oberkampf → La Défense), en accéléré ×8.

## Organisation

| Dossier | Contenu |
| --- | --- |
| `Ligne/` | L'app SwiftUI (iOS 17+) |
| `LigneWidgets/` | La Live Activity (écran verrouillé, Dynamic Island) |
| `Shared/` | Code commun à l'app et au widget |
| `Packages/LigneCore/` | Le cœur testable : modèles, client PRIM, suivi de trajet, formats français |
| `proxy/` | Le relais Cloudflare Worker qui garde la clé PRIM secrète |
| `Config/` | Réglages de build (identifiants, adresse du relais) |
| `.github/workflows/` | Tests automatiques et envoi sur TestFlight |

Le projet Xcode n'est pas dans git : il est généré par [XcodeGen](https://github.com/yonaskolb/XcodeGen) à partir de `project.yml`.

## Pourquoi un relais ?

Une clé API placée dans une app iPhone peut être extraite par n'importe qui. L'app appelle donc le relais, qui ajoute la clé PRIM côté serveur et ne laisse passer que les 5 routes utilisées. Il met aussi en cache l'état des lignes (2 min) et les recherches de lieux (1 h) pour ménager le quota PRIM (1 000 requêtes par jour par défaut).

## Mise en route

### 1. Déployer le relais (gratuit, 5 minutes)

Il faut un compte [Cloudflare](https://dash.cloudflare.com/sign-up).

**Depuis GitHub (sans rien installer)** : dans Cloudflare, ouvrez Workers & Pages une première fois pour choisir votre sous-domaine `*.workers.dev`, puis créez un jeton API (My Profile › API Tokens › modèle « Edit Cloudflare Workers »). Ajoutez dans les secrets GitHub (voir l'étape 3) `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID` (visible sur la page d'accueil Workers), `PRIM_API_KEY` et `LIGNE_PROXY_TOKEN`, puis lancez Actions › **Relais PRIM** › Run workflow. L'adresse du relais est `ligne-prim-proxy.<votre-sous-domaine>.workers.dev`.

**Ou depuis un ordinateur** avec Node.js :

```sh
cd proxy
npx wrangler@3 login
npx wrangler@3 deploy                  # affiche l'adresse, ex. ligne-prim-proxy.votre-compte.workers.dev
npx wrangler@3 secret put PRIM_API_KEY # collez votre clé PRIM
npx wrangler@3 secret put APP_TOKEN    # inventez un long jeton aléatoire, ex. sortie de `openssl rand -hex 24`
```

Vérification : `https://<adresse>/health` doit répondre `{"ok":true}`.

### 2. Préparer Apple (une seule fois)

1. **Team ID** : [developer.apple.com/account](https://developer.apple.com/account) › Membership details (10 caractères).
2. **Identifiant de l'app** : choisissez-en un, par ex. `fr.votrenom.ligne`. Déclarez-le dans Certificates, Identifiers & Profiles › Identifiers › « + » › App IDs, sans option particulière.
3. **Fiche App Store Connect** : [appstoreconnect.apple.com](https://appstoreconnect.apple.com) › Apps › « + » › Nouvelle app, avec cet identifiant.
4. **Clé API** : App Store Connect › Utilisateurs et accès › Intégrations › Clés App Store Connect › « + », rôle **Admin** (nécessaire pour que la signature soit gérée automatiquement dans le cloud). Notez le **Key ID** et l'**Issuer ID**, téléchargez le fichier `.p8` (une seule fois possible).

### 3. Configurer GitHub

Dans le dépôt : Settings › Secrets and variables › Actions.

**Variables** (onglet Variables) :

| Nom | Exemple |
| --- | --- |
| `LIGNE_TEAM_ID` | `ABCDE12345` |
| `LIGNE_BUNDLE_ID` | `fr.votrenom.ligne` |
| `LIGNE_PROXY_HOST` | `ligne-prim-proxy.votre-compte.workers.dev` (sans `https://`). Facultatif : vide, l'app est en mode démo. |
| `TESTER_EMAIL` | l'adresse de votre compte App Store Connect. Facultatif : le workflow vous ajoute alors au groupe de test interne « Équipe Ligne », qui reçoit chaque nouveau build. |

**Secrets** (onglet Secrets) :

| Nom | Contenu |
| --- | --- |
| `ASC_KEY_ID` | Key ID de la clé API |
| `ASC_ISSUER_ID` | Issuer ID |
| `ASC_KEY_P8` | tout le contenu du fichier `.p8`, collé tel quel (lignes `BEGIN`/`END PRIVATE KEY` comprises) |
| `LIGNE_PROXY_TOKEN` | le même jeton que `APP_TOKEN` du relais |
| `PRIM_API_KEY` | votre clé PRIM (seulement pour le workflow Relais PRIM) |
| `CLOUDFLARE_API_TOKEN` | jeton API Cloudflare (seulement pour le workflow Relais PRIM) |
| `CLOUDFLARE_ACCOUNT_ID` | identifiant de compte Cloudflare (seulement pour le workflow Relais PRIM) |

### 4. Envoyer sur TestFlight

Onglet **Actions** › **TestFlight** › **Run workflow**. Le build apparaît dans App Store Connect › TestFlight après le traitement par Apple (souvent 10 à 30 minutes). Si `TESTER_EMAIL` est renseignée, vous recevez l'invitation TestFlight par e-mail ; sinon, ajoutez-vous à la main dans TestFlight › Test interne. Installez ensuite l'app **TestFlight** sur l'iPhone.

Chaque lancement prend un nouveau numéro de build. Pousser un tag `v1.1` lance aussi l'envoi.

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
