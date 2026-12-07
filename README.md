# DBLTrack

Suivi du poste DBL (dépose bon de livraison) sur iPhone : imprimantes automatiques, fermeuses à coiffe, poseuse de séparateurs, convoyeurs. Tout se note **en un appui**, les statistiques se font toutes seules.

## Ce que fait l'app

- **Poste** : un gros bouton par machine, *Signaler une panne* → *Remise en route* (chrono de l'arrêt en direct, cause en un appui, facultative).
- **Consommables** : sur chaque machine, *remplir* (papier, coiffes, séparateurs…) et *palette* pour le changement de palette, avec le compte du jour.
- **Bourrages**, **déblocages de convoyeur** (avec l'endroit en appui long), **actions perso** (appel maintenance, nettoyage…), **notes**.
- **Prod stoppée** : un appui quand la ligne s'arrête, un quand elle repart. L'arrêt se lie tout seul aux pannes en cours et à ce qui est noté pendant (palette, poubelles, convoyeur…) ; réparer la dernière panne liée relance la prod. Les stats donnent le temps de prod perdu par cause et la part des pannes qui stoppent la prod.
- **Nettoyage** sur chaque machine : un appui au début, un à la fin ; la machine est comptée à l'arrêt (sans être une panne), et le nettoyage se lie à l'arrêt de prod.
- **Vider les poubelles** en un appui (actions rapides).
- **Colis** : en fin de poste, l'app demande le nombre de colis affiché par chaque imprimante ; stats de colis par poste, par heure de marche, colis perdus pendant les arrêts, meilleur poste.
- **Supprimer une journée** entière (Historique : glisser vers la gauche, ou en bas du bilan du jour), avec « Annuler ».
- **Toilettes** et **pause** : un appui pour commencer, un pour finir.
- **Poste** démarré automatiquement à la première action, terminé d'un appui ; un poste oublié se clôt tout seul après 14 h.
- **Erreurs** : bandeau « Annuler » après chaque action ; deux appuis en moins de 10 s sur une panne l'effacent ; **appui long** sur n'importe quel bouton pour noter « il y a 5 min », « il y a 15 min » ou une heure précise.
- **Écran verrouillé et Dynamic Island** (Live Activity) : l'état des machines, et des boutons qui marchent sans déverrouiller (panne/remise en route de chaque machine, WC, pause, convoyeur).
- **Centre de contrôle, bouton Action, Siri** (iOS 18) : Toilettes, Pause, Convoyeur, Début et fin de poste.
- **Journal** : bilan de la journée (disponibilité, temps d'arrêt, MTTR, consommables, pauses), frise heure par heure, incidents par heure, liste modifiable, historique de tous les postes.
- **Statistiques** sur 7, 30, 90 jours ou tout : disponibilité par poste, temps d'arrêt par jour et par machine, causes, heures et jours les plus chargés, rythme des remplissages, durée d'une palette, pauses perso, records, phrases de synthèse.
- **Partage** : bilan du poste en texte (SMS, WhatsApp, Teams…), export CSV pour Excel, sauvegarde et restauration complètes.
- Données **sur l'iPhone uniquement** (et dans sa sauvegarde iCloud). Un jeu d'exemple de 3 semaines permet de découvrir les stats.

## Organisation

| Dossier | Contenu |
| --- | --- |
| `DBLTrack/` | L'app SwiftUI (iOS 17+) |
| `DBLWidgets/` | Live Activity (écran verrouillé, Dynamic Island) et commandes du centre de contrôle |
| `Shared/` | Code commun à l'app et à l'extension (état de la Live Activity, intentions) |
| `Packages/DBLCore/` | Le cœur testé : règles du journal, enregistrement, statistiques, exports |
| `Config/` | Réglages de build (identifiants) |
| `scripts/` | Automatisation App Store Connect, icône |
| `.github/workflows/` | Tests, compilation, envoi sur TestFlight |

Le projet Xcode n'est pas dans git : il est généré par [XcodeGen](https://github.com/yonaskolb/XcodeGen) à partir de `project.yml`.

## TestFlight

Même clé API App Store Connect que pour les autres apps (rôle **Admin**).

1. **Secrets GitHub** du dépôt : Settings › Secrets and variables › Actions › New repository secret : `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (tout le contenu du fichier `.p8`).
   En attendant, les envois partent de la branche `dbltrack-testflight` du dépôt de Ligne (`Anth-off/idfm-ios`), qui a déjà ces secrets : pousser `main` sur cette branche lance un envoi.
2. **Actions › DBLTrack TestFlight › Run workflow**. Le workflow déclare `com.anthoff.dbltrack` et `com.anthoff.dbltrack.widgets` chez Apple, puis, si la fiche de l'app n'existe pas, **attend 30 min** qu'elle soit créée : App Store Connect › Apps › « + » › Nouvelle app (iOS, nom « DBLTrack », langue Français, identifiant `com.anthoff.dbltrack`, SKU au choix). Il reprend tout seul dès qu'elle existe.
3. Il compile, signe, envoie, crée le groupe interne « Équipe DBLTrack » et y ajoute le titulaire du compte. L'invitation TestFlight arrive par e-mail une fois le build traité par Apple (10 à 30 min).

**Invitation TestFlight** (onglet Actions) renvoie l'invitation et affiche l'état des derniers builds. Pousser un tag `v1.1` lance aussi un envoi.

Variables facultatives (onglet Variables) : `APP_BUNDLE_ID`, `APP_TEAM_ID`, `TESTER_EMAIL`.

> Dépôt privé : chaque minute macOS de GitHub Actions compte pour 10 dans le quota gratuit (2 000 min/mois), soit environ 100 à 150 min par envoi TestFlight. En public, les builds sont gratuits et illimités ; le code ne contient aucune donnée du poste.

## Développer sur un Mac

```sh
brew install xcodegen
cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig   # puis remplissez-le
xcodegen generate
open DBLTrack.xcodeproj
```

## Tests

```sh
swift test --package-path Packages/DBLCore   # règles du journal, stats, exports (macOS ou Linux)
python3 scripts/test_asc.py                  # automatisation App Store Connect
```

Le workflow **CI** lance ces tests et compile l'app à chaque push.
