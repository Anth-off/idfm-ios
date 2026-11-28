# Ligne

Suivi de trajet en Île-de-France, façon GPS, avec les données temps réel d'Île-de-France Mobilités (API PRIM).

- **Recherche** : départ (votre position ou un lieu), arrivée, heure, option « sans escaliers ».
- **Itinéraires** : durée, heure d'arrivée, enchaînement des lignes aux couleurs officielles, prochain départ, prix.
- **Guidage** : carte sombre, position estimée en temps réel (même sous terre, d'après les horaires), arrêts restants, consigne en grand.
- **Correspondance** : étapes à pied et prochains passages en direct, avec le train que vous aurez à temps.
- **Écran verrouillé et Dynamic Island** : Live Activity qui avance toute seule.
- **Trafic** : état des lignes de métro et de RER.
- **Mode démo** : sans accès PRIM configuré, l'app rejoue un vrai trajet enregistré (Oberkampf → La Défense), en accéléré ×8.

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

**Variables facultatives** (onglet Variables) : `LIGNE_BUNDLE_ID` pour un autre identifiant, `LIGNE_TEAM_ID` si le Team ID n'est pas retrouvé, `TESTER_EMAIL` pour inviter une autre adresse que celle du titulaire.

## Vraies données PRIM

Trois possibilités, choisies automatiquement à chaque build :

| Réglage | Données | Pour qui |
| --- | --- | --- |
| rien | démo : un vrai trajet enregistré, rejoué en accéléré | essayer l'app |
| secret `PRIM_API_KEY` | PRIM en direct, la clé est intégrée à l'app | usage personnel (TestFlight interne) : quiconque possède l'app pourrait extraire la clé |
| variable `LIGNE_PROXY_HOST` + secret `LIGNE_PROXY_TOKEN` | PRIM via le relais, la clé reste sur le serveur | app partagée ou publique |

### Le relais Cloudflare (gratuit)

Le relais ajoute la clé PRIM côté serveur, ne laisse passer que les 5 routes utilisées par l'app et met en cache l'état des lignes (2 min) et les recherches de lieux (1 h) pour ménager le quota PRIM (1 000 requêtes par jour par défaut).

**Depuis GitHub** : dans [Cloudflare](https://dash.cloudflare.com/sign-up), ouvrez Workers & Pages une première fois pour choisir votre sous-domaine `*.workers.dev`, puis créez un jeton API (My Profile › API Tokens › modèle « Edit Cloudflare Workers »). Ajoutez les secrets `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID` (page d'accueil Workers), `PRIM_API_KEY` et `LIGNE_PROXY_TOKEN` (un long jeton inventé), puis lancez Actions › **Relais PRIM**. Ajoutez enfin la variable `LIGNE_PROXY_HOST` = `ligne-prim-proxy.<votre-sous-domaine>.workers.dev` et relancez TestFlight.

**Ou depuis un ordinateur** avec Node.js :

```sh
cd proxy
npx wrangler@3 login
npx wrangler@3 deploy                  # affiche l'adresse du relais
npx wrangler@3 secret put PRIM_API_KEY # collez votre clé PRIM
npx wrangler@3 secret put APP_TOKEN    # le même jeton que LIGNE_PROXY_TOKEN
```

Vérification : `https://<adresse>/health` doit répondre `{"ok":true}`.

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
