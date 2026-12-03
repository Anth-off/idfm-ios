# Témoin

App iPhone qui enregistre comme le Dictaphone, mais pensée pour garder une preuve de ce qui est dit
(au travail ou ailleurs) :

- **Tout est enregistré**, iPhone verrouillé ou dans la poche. L'original (`original.aac`) n'est jamais
  modifié et survit à une coupure brutale (batterie, app fermée).
- **Seuls les passages avec des voix sont gardés** dans le fichier final (`voix.m4a`), mis bout à bout
  avec un bip court à chaque coupure.
- **Les voix sont nettoyées** des bruits de machines et de pas (filtre passe-haut, réduction de bruit
  Wiener ou isolation de la voix d'Apple, niveau des voix égalisé).
- **Preuve d'intégrité** : empreinte SHA-256 de l'original et horodatage certifié RFC 3161
  (Sectigo, DigiCert ou FreeTSA). Seule l'empreinte quitte l'iPhone, jamais le son.
- **Rapport PDF** avec l'heure réelle de chaque passage, et export complet en `.zip`.
- **Démarrage en une seconde** : bouton Action, Centre de contrôle, écran verrouillé, toucher le dos, Siri.
  Live Activity sur l'écran verrouillé et dans la Dynamic Island, avec Pause et Arrêter.
- Pause automatique pendant un appel, reprise ensuite ; verrouillage Face ID ; écran noir discret.

## Organisation

| Dossier | Contenu |
| --- | --- |
| `Packages/VoiceCore` | Le cœur testable : détection des voix (SoundAnalysis), découpe, nettoyage, fichier « voix », empreintes, horodatage RFC 3161. |
| `Temoin` | L'app SwiftUI : enregistrement, traitement, lecteur, rapport, écrans. |
| `TemoinWidgets` | Live Activity et commande du Centre de contrôle / bouton Action / écran verrouillé. |
| `Shared` | Ce qui est commun à l'app et à l'extension (intentions, Live Activity). |
| `scripts` | App Store Connect (`asc.py`), clé API, icône. |

## Compiler

Sur un Mac avec Xcode 26 : copier `Config/Secrets.example.xcconfig` en `Config/Secrets.xcconfig`,
y mettre son identifiant d'équipe, puis `brew install xcodegen && xcodegen` et ouvrir `Temoin.xcodeproj`.

Tests du cœur audio (voix de synthèse de macOS, bruits de machine et de pas simulés) :

```sh
swift test --package-path Packages/VoiceCore
TEMOIN_NETWORK_TESTS=1 swift test --package-path Packages/VoiceCore   # avec les serveurs d'horodatage
```

## TestFlight

Chaque envoi sur la branche `temoin-testflight` lance :

- **Témoin CI** : tests du cœur audio sur Mac et captures d'écran de l'app sur simulateur (artefact `captures`) ;
- **Témoin TestFlight** : déclare les identifiants chez Apple, archive, signe et envoie le build,
  puis ajoute le titulaire du compte au groupe de test interne « Équipe Témoin ».

Secrets GitHub nécessaires : `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8` (clé API App Store Connect, rôle Admin).
La seule étape manuelle : créer une fois la fiche de l'app dans App Store Connect (le workflow l'attend et
affiche la marche à suivre).

## Vérifier un enregistrement

```sh
shasum -a 256 original.aac   # à comparer à l'empreinte du rapport
openssl ts -verify -data original.aac -in horodatage.tsr -CAfile /etc/ssl/certs/ca-certificates.crt
```

Cette app ne donne pas d'avis juridique : l'usage d'un enregistrement fait à l'insu des personnes est encadré
par la loi (voir l'écran « Ce que dit la loi »).
