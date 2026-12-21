# Serveur Mon Réseau IDF

Le serveur des comptes de l'app : **Se connecter avec Apple**, profil, lieux (maison, travail), favoris,
réglages, historique des trajets et des validations Navigo, et les **habitudes** qui en sont tirées
(trajets fréquents et heure habituelle de départ, lignes les plus prises, bilan des derniers mois).

- Node.js 24, **aucune dépendance** (le module `node:sqlite` intégré suffit) ; une base SQLite dans un volume Docker.
- Caddy devant, pour le HTTPS (certificat Let's Encrypt obtenu et renouvelé tout seul).
- Sans compte, l'app fonctionne comme avant : tout reste sur l'iPhone.

## Jumeler Android depuis l’iPhone

Dans le profil Android, lancez le jumelage. Dans **Profil › Jumeler un Android** sur l’iPhone connecté, saisissez les huit chiffres. Comparez les six chiffres de contrôle sur les deux appareils, puis confirmez. La demande expire au bout de trois minutes et le code du Pass reste indépendant. L’iPhone permet aussi de révoquer tous les Android du compte.

Les demandes temporaires restent en mémoire. Seul l’appareil qui possède la clé aléatoire du début peut recevoir sa propre session, une seule fois après accord. Une session jumelée ne peut pas en autoriser une autre. Le workflow **CI** avec **serveur_jumelage** sauvegarde la base, met à jour l’API et vérifie l’authentification sans réattribuer le propriétaire.

## Accès offerts au Pass Réseau

`GET /v1/pass` exige une session. Il donne le code aléatoire du compte et son droit offert, avec une date de fin éventuelle en secondes Unix. Seul le propriétaire reçoit la liste des codes bénéficiant d’un cadeau. Les routes `POST /v1/pass/gift` et `POST /v1/pass/revoke` vérifient son rôle en base avant toute modification. Le code sert à désigner le destinataire. Les achats sont gérés séparément par StoreKit sur l’iPhone.

La désignation initiale du propriétaire exige une action manuelle autorisée. L’option `serveur_proprietaire` du workflow CI applique la migration ciblée après sauvegarde, vérifie le service puis recherche un seul compte existant associé à des tranches d’enregistrements. Seuls les noms des dossiers et la présence de fichiers sont examinés. La commande refuse un résultat absent ou ambigu. Aucun démarrage ni appel HTTP ne peut attribuer ce rôle. La suppression du compte efface ses droits et laisse le verrou d’initialisation en place.

## Installer sur Hetzner (une fois, ~15 minutes, rien à taper sur le serveur)

C'est GitHub qui se connecte au serveur et installe tout (Docker, configuration, HTTPS, sauvegardes).

1. **Une clé SSH dédiée**, sur votre ordinateur, sans mot de passe (GitHub doit pouvoir l'utiliser seul) :
   - Mac (Terminal) : `ssh-keygen -t ed25519 -C "mon-reseau-idf" -N "" -f ~/.ssh/mon_reseau_idf`
   - Windows (PowerShell) : `ssh-keygen -t ed25519 -C "mon-reseau-idf" -f "$env:USERPROFILE\.ssh\mon_reseau_idf"`,
     puis Entrée deux fois (pas de mot de passe).
2. **La clé publique à Hetzner** — copiez-la :
   Mac `pbcopy < ~/.ssh/mon_reseau_idf.pub` · Windows `Get-Content "$env:USERPROFILE\.ssh\mon_reseau_idf.pub" | Set-Clipboard`,
   puis [console.hetzner.cloud](https://console.hetzner.cloud) › *Security › SSH keys › Add SSH key*, collez, nom « Mon Réseau IDF ».
3. **Le serveur** — *Add Server* : emplacement Falkenstein, Nuremberg ou Helsinki, image **Ubuntu 24.04**, le plus petit
   type x86 (largement suffisant), **IPv4 cochée** (GitHub ne joint pas les serveurs IPv6 seuls), la clé de l'étape 2.
   Notez son adresse IPv4.
4. **Les secrets GitHub** — *Settings › Secrets and variables › Actions › New repository secret* :
   - `HETZNER_HOST` : l'adresse IPv4 du serveur ;
   - `HETZNER_SSH_KEY` : la clé **privée** (Mac `pbcopy < ~/.ssh/mon_reseau_idf` · Windows
     `Get-Content "$env:USERPROFILE\.ssh\mon_reseau_idf" | Set-Clipboard`). Elle ne va que là : ni dans le dépôt, ni par message.
5. **Installer** — lancez le workflow **TestFlight** (onglet Actions) : il installe d'abord le serveur (Docker, envoi,
   démarrage, vérification en HTTPS sur `https://<adresse-en-tirets>.sslip.io`, un nom qui pointe tout seul vers
   l'adresse du serveur : pas besoin d'acheter un domaine), puis construit l'app reliée à ce serveur. Le profil propose
   alors « Se connecter avec Apple ». Le workflow **Serveur** seul (mises à jour du serveur sans nouvelle app) est
   disponible une fois le code fusionné dans `main`.

### Options

- **Votre nom de domaine** : un enregistrement DNS **A** (`api.votre-domaine.fr` → l'adresse IPv4), puis une variable
  GitHub `LIGNE_ACCOUNT_HOST` = `api.votre-domaine.fr`, et relancez **Serveur** puis **TestFlight**.
- **Adresse de contact** de la politique de confidentialité : variable GitHub `CONTACT_EMAIL`.
- **Clé « Sign in with Apple »** (recommandée) : Apple exige qu'une app qui crée des comptes permette de les supprimer
  et, à la suppression, **révoque** l'accès à l'identifiant Apple. Sur
  [developer.apple.com](https://developer.apple.com/account/resources/authkeys/list) › *Keys* › **+** : nom
  « Mon Réseau IDF », cochez **Sign in with Apple** › *Configure* › App ID principal `com.anthoff.ligne` › *Save*,
  *Continue*, *Register*, **Download** (le fichier `AuthKey_XXXXXXXXXX.p8` ne se télécharge qu'une fois). Puis dans GitHub :
  secret `APPLE_SIGNIN_KEY_P8` (le contenu du fichier), variables `APPLE_SIGNIN_KEY_ID` (les 10 caractères du nom du
  fichier) et `LIGNE_TEAM_ID` (votre Team ID, en haut à droite du site développeur). Relancez **Serveur**.
- La capacité « Sign in with Apple » de l'identifiant de l'app est activée automatiquement par le workflow TestFlight.
- **Voix naturelles des annonces** (facultatif) : une clé API OpenAI ([platform.openai.com](https://platform.openai.com/api-keys)
  › *API keys* › *Create new secret key*), avec un plafond de dépenses mensuel dans *Settings › Limits*. Dans GitHub :
  secret `OPENAI_API_KEY` ; variable `VOICE_DAILY_CHARS` pour changer le plafond du serveur (50000 caractères envoyés
  à OpenAI par jour, si vide). Relancez **Serveur**. Sans clé, les annonces gardent la voix de l'iPhone.

La configuration du serveur (`/opt/mon-reseau-idf/.env`) est réécrite à chaque déploiement d'après ces réglages GitHub.

### À la main (sans GitHub)

Sur le serveur (`ssh root@IP`) : `curl -fsSL https://get.docker.com | sh`, copiez le dossier `server/` dans
`/opt/mon-reseau-idf` (`rsync -az server/ root@IP:/opt/mon-reseau-idf/`), créez `.env` d'après `.env.example`, déposez
la clé Apple dans `secrets/`, puis `docker compose up -d --build`.

### Donner un accès SSH à un agent (IA dans le cloud, autre ordinateur)

Depuis un téléphone, sans rien taper sur le serveur ni montrer de secret :

1. L'agent crée sa propre clé, chez lui : `ssh-keygen -t ed25519 -N "" -f ~/.ssh/agent_ia`, puis donne la ligne de
   `~/.ssh/agent_ia.pub` (sa clé **publique**, qui commence par `ssh-ed25519` : elle n'est pas secrète). Sa clé privée
   ne quitte jamais sa machine.
2. Onglet *Actions* › **CI** › *Run workflow* (sur la branche qui contient ce réglage), champ « Accès SSH d'un agent » :
   collez cette ligne. Le résumé du lancement montre l'empreinte de la clé ajoutée et celle du serveur.
3. L'agent se connecte en `root@<adresse IPv4 du serveur>` (console Hetzner) et vérifie, la première fois, que
   l'empreinte annoncée par le serveur est bien celle du résumé.

C'est un accès complet au serveur, donc aux données des utilisateurs. Pour le retirer : même champ, `retirer` (toutes les
clés ajoutées ainsi partent, celle de GitHub reste) ; `liste` montre les empreintes sans rien changer.

### Sauvegardes

La base est un seul fichier dans le volume `donnees`. Le workflow **Serveur** programme une copie cohérente datée
chaque nuit à 3 h (les 14 dernières sont gardées, dans `/data/sauvegardes` du conteneur). Pour en récupérer une :
`docker compose cp api:/data/sauvegardes ./sauvegardes` dans `/opt/mon-reseau-idf`. L'option *Backups* de Hetzner
sauvegarde en plus le serveur entier (+20 %).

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

## Pont MCP (Claude ↔ agent IA)

Sous `/pont/` (voir `src/pont.js`) : l'agent IA de l'utilisateur suit Claude en temps réel et lui envoie des instructions.

- **Installation** : un lien à usage unique `https://<serveur>/pont/installer#…`, donné par Claude. Le code ne garde que
  son empreinte (`HASH_INSTALLATION`, ou la variable `PONT_HASH_INSTALLATION`). La page crée la clé de l'agent et la
  montre une fois.
- **Agent** : serveur MCP (HTTP « streamable », réponses JSON) sur `https://<serveur>/pont/mcp/<clé agent>`
  (ou `/pont/mcp` avec `Authorization: Bearer <clé agent>`). Outils : `etat_claude`, `suivre_claude` (curseur, attente
  jusqu'à 25 s), `envoyer_instruction`, `suivi_instructions`. Agent local (stdio) : `npx -y mcp-remote <adresse>`.
- **Claude** : chaque session crée sa clé et n'en donne que l'empreinte SHA-256, par la CI (`ci.yml`, entrée
  `pont_claude`) ; le serveur l'accepte avec un jeton que seuls lui et la CI savent calculer (dérivé de `PRIM_API_KEY`).
  Ensuite, en-tête `X-Pont-Key` : `POST /pont/claude/journal`, `GET /pont/claude/instructions?attendre=25`,
  `POST /pont/claude/instructions/<id>` (`lue`, `en_cours`, `faite`, `refusee`).
- **Suivi en direct** pour l'utilisateur : `https://<serveur>/pont/suivi#<clé agent>`.
- Données dans `/data/pont.db` (seulement les empreintes des clés). `PONT=off` coupe le pont. Nouvelles clés : nouvelle
  empreinte dans le code, puis déploiement.

## Développer

```sh
cd server
npm test                                   # tests (Node 22.13 ou plus récent)
DATABASE_PATH=./data/dev.db npm start      # http://localhost:8080
```
