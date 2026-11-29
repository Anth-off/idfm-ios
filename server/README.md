# Serveur Mon Réseau IDF

Le serveur des comptes de l'app : **Se connecter avec Apple**, profil, lieux (maison, travail), favoris,
réglages, historique des trajets et des validations Navigo, et les **habitudes** qui en sont tirées
(trajets fréquents et heure habituelle de départ, lignes les plus prises, bilan des derniers mois).

- Node.js 24, **aucune dépendance** (le module `node:sqlite` intégré suffit) ; une base SQLite dans un volume Docker.
- Caddy devant, pour le HTTPS (certificat Let's Encrypt obtenu et renouvelé tout seul).
- Sans compte, l'app fonctionne comme avant : tout reste sur l'iPhone.

## Installer sur Hetzner (une fois, ~20 minutes)

1. **Serveur** — sur [console.hetzner.cloud](https://console.hetzner.cloud) : *Add Server*, emplacement Falkenstein,
   Nuremberg ou Helsinki (Union européenne), image **Ubuntu 24.04**, type **CX22** (largement suffisant), votre clé SSH.
   Cochez *Backups* si vous voulez une sauvegarde quotidienne du serveur entier (+20 %).
2. **Pare-feu** — *Firewalls › Create* : autorisez en entrée TCP 22, 80, 443 et UDP 443 ; appliquez-le au serveur.
3. **Nom de domaine** — chez votre registraire, un enregistrement **A** `api.votre-domaine.fr` → l'adresse IPv4 du serveur
   (et **AAAA** → son IPv6). Le nom doit répondre avant le premier démarrage, pour le certificat HTTPS.
4. **Docker** — connectez-vous (`ssh root@IP`) puis :
   ```sh
   curl -fsSL https://get.docker.com | sh
   mkdir -p /opt/mon-reseau-idf
   ```
5. **Les fichiers** — depuis votre Mac, dans le dépôt :
   ```sh
   rsync -az --exclude .env --exclude secrets server/ root@IP:/opt/mon-reseau-idf/
   ```
   (ou `git clone` du dépôt sur le serveur et `cd idfm-ios/server`).
6. **La configuration** — sur le serveur :
   ```sh
   cd /opt/mon-reseau-idf
   cp .env.example .env && nano .env      # DOMAIN, CONTACT_EMAIL, et la clé Apple (étape suivante)
   mkdir -p secrets                       # y déposer AuthKey_XXXXXXXXXX.p8
   docker compose up -d --build
   curl https://api.votre-domaine.fr/health   # → {"ok":true}
   ```
7. **L'app** — dans GitHub, *Settings › Secrets and variables › Actions › Variables* : créez
   `LIGNE_ACCOUNT_HOST` = `api.votre-domaine.fr` (sans `https://`), puis relancez le workflow **TestFlight**.
   Le profil de l'app (bouton en haut à droite de l'accueil) propose alors « Se connecter avec Apple ».

### La clé « Sign in with Apple » (recommandée)

Apple exige qu'une app qui crée des comptes permette de les supprimer, et qu'à la suppression elle **révoque**
l'accès à l'identifiant Apple. Pour cela le serveur a besoin d'une clé :

1. [developer.apple.com](https://developer.apple.com/account/resources/authkeys/list) › *Keys* › **+** :
   nom « Mon Réseau IDF », cochez **Sign in with Apple** › *Configure* › App ID principal `com.anthoff.ligne` › *Save*,
   *Continue*, *Register*, puis **Download** (le fichier `AuthKey_XXXXXXXXXX.p8` ne se télécharge qu'une fois).
2. Copiez-le dans `/opt/mon-reseau-idf/secrets/` et renseignez dans `.env` : `APPLE_TEAM_ID` (10 caractères, en haut à
   droite du site développeur), `APPLE_KEY_ID` (les 10 caractères du nom du fichier) et `APPLE_PRIVATE_KEY_FILE`.
3. `docker compose up -d` pour prendre en compte.

La capacité « Sign in with Apple » de l'identifiant de l'app est activée automatiquement par le workflow TestFlight.

### Mettre à jour

- À la main : `rsync` comme à l'étape 5, puis `docker compose up -d --build`.
- Automatiquement : renseignez les secrets GitHub `HETZNER_HOST` (IP ou nom du serveur), `HETZNER_SSH_KEY`
  (une clé privée SSH dédiée, dont la clé publique est dans `~/.ssh/authorized_keys` du serveur) et, si ce n'est pas
  `root`, `HETZNER_USER`. Le workflow **Serveur** teste puis déploie dans `/opt/mon-reseau-idf` (sans toucher à `.env`
  ni à `secrets/`).

### Sauvegardes

La base est un seul fichier dans le volume `donnees`. Une copie cohérente datée (14 gardées), chaque nuit à 3 h :

```sh
crontab -e
0 3 * * * cd /opt/mon-reseau-idf && docker compose exec -T api node --disable-warning=ExperimentalWarning src/backup.js
```

Les copies sont dans le volume (`/data/sauvegardes`). Pour en récupérer une :
`docker compose cp api:/data/sauvegardes ./sauvegardes`.

## L'API

Toutes les réponses sont en JSON ; les erreurs ont la forme `{"error": {"code", "message"}}` (message en français).
Les routes `/v1/…` (sauf la connexion) demandent l'en-tête `Authorization: Bearer <jeton de session>`.

| Route | Rôle |
| --- | --- |
| `POST /v1/auth/apple` | Connexion : `{identityToken, nonce, authorizationCode?, name?: {givenName, familyName}, device?}` → `{token, expiresAt, user, created}` |
| `POST /v1/auth/logout` | Ferme la session |
| `GET /v1/me` | Le compte et le nombre d'éléments par sorte |
| `PATCH /v1/me` | Change le nom affiché `{name}` |
| `DELETE /v1/me` | Supprime le compte et toutes ses données, révoque l'accès Apple |
| `GET /v1/me/export` | Toutes les données du compte |
| `GET /v1/sync?since=N` | Les éléments modifiés depuis la version `N` → `{items, cursor, more}` |
| `POST /v1/sync` | Envoie des éléments `{since, items}` et reçoit ceux modifiés depuis `since` |
| `GET /v1/habits` | Les habitudes calculées depuis les trajets |
| `GET /confidentialite` | La politique de confidentialité (adresse à donner dans App Store Connect) |
| `GET /health` | État du serveur |

Un élément synchronisé : `{kind, id, updatedAt, deleted, data}` — `kind` parmi `place`, `favorite`, `trip`,
`validation`, `setting` ; `updatedAt` en millisecondes (heure de l'appareil) ; `data` le contenu JSON, en texte.
Pour chaque élément, **la modification la plus récente gagne** ; une suppression laisse un « fantôme » (`deleted`)
pour que les autres appareils l'apprennent.

Sécurité : le jeton d'identité Apple est vérifié (signature avec les clés publiques d'Apple, émetteur, app, expiration,
nonce) ; les jetons de session sont aléatoires (256 bits) et seule leur empreinte SHA-256 est gardée ; connexions
limitées à 20 tentatives par adresse toutes les 10 minutes.

## Développer

```sh
cd server
npm test                                   # tests (Node 22.13 ou plus récent)
DATABASE_PATH=./data/dev.db npm start      # http://localhost:8080
```
