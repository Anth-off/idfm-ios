# Mon Réseau IDF sur Android

Comparaison de l’application iPhone 1.4.1 avec l’APK privé Android. La colonne centrale indique les principales fonctions présentes dans la première version Android, build 212. La dernière indique celles ajoutées depuis.

| Où aller | Déjà disponible sur Android | Ajouts du nouvel APK |
| --- | --- | --- |
| Accueil et recherche | Adresses, gares, favoris, lieux récents, horaires | Écran de bienvenue, découverte des nouveautés, choix d’un point sur la carte, lieux proches, vélos et places libres, rendez-vous du calendrier sur autorisation, retour de nuit et rappels du dernier départ |
| Itinéraires | Tri, horaires, accessibilité, variantes, plan B, détail du trajet | Carte plein écran, rappel des étapes pendant le guidage, reprise d’une recherche en échec au retour du réseau |
| Guidage | Voix, GPS, capteurs, arrêts, horaires réels, notifications | Reprise après interruption, correction de station, refus d’une montée détectée, annulation d’une correction, correspondances à risque, autre trajet proposé, accès aux stations quand ils sont connus, annonces à quai, préparation des annonces vocales en ligne, veille GPS intermittente en tunnel, conseils de placement, aide et sécurité |
| Carte | Lignes, véhicules, filtrage, arrêts, détail d’une course | Modèles 3D de l’iPhone, éclairage, affichage météo, suivi d’un véhicule par notification, zoom sur un lieu, suivi de la rame en plein écran |
| Trafic | État du réseau et affluence | Fiche de ligne, perturbations, signalements des voyageurs, votes et recherche en évitant la ligne |
| Partage | Lien de suivi, résumé du trajet | Nom d’expéditeur, copie du lien, choix d’un contact, préparation de SMS lors des changements et à l’arrivée. Chaque SMS est validé dans la messagerie |
| Historique | Trajets guidés, bilan carbone, estimation des dépenses | Navigation par mois, détail, correction de descente, saisie des passages Navigo, PDF mensuel, informations pour un justificatif de retard, statistiques par période, records, habitudes et collections de lignes |
| Profil | Jumelage iPhone, synchronisation des favoris et trajets, gestion des cadeaux pour le propriétaire | Réglages et validations synchronisés, habitudes et alertes du compte, export, suppression du compte avec confirmation |
| Pass Réseau | Comparaisons par période, thèmes, français fun, 30 icônes | Nouveaux bilans et historique enrichi accessibles dans cette version privée |
| Réglages et diagnostic | Langues, voix, permissions | Mode démo, statistiques d’utilisation locales facultatives, réduction des effets et économie d’énergie, options d’alertes et de partage, calendrier, licences, état du GPS et des capteurs, repères, enregistrements locaux, export et gestion des copies du compte |

## Comparatif visuel depuis le build 216

La référence est l’interface SwiftUI du dépôt. Les huit [captures de l’iPhone](../store/captures) et le [visuel du Pass](../store/pass-reseau/mensuel.png) servent de repères supplémentaires. Certaines captures datent d’avant l’ajout du Pass. Dans ce cas, l’organisation actuelle de la vue SwiftUI prévaut.

| Écran ou parcours | Différence observée sur Android | Présentation retenue |
| --- | --- | --- |
| Navigation | Barre pleine largeur, témoin de trafic absent | Barre flottante avec les icônes du projet, fond de sélection et compteur de perturbations. La couleur du Pass est indépendante des états vert, orange et rouge. |
| Bienvenue, nouveautés et pages vides | Titres et cartes de texte | Logo, titre en dégradé, liste illustrée et bouton fixe. La mascotte accompagne les écrans vides. |
| Accueil, favoris et récents | Profil et statut côte à côte, favoris horizontaux, trafic en texte | Titre condensé, profil rond, favoris verticaux et grille des lignes avec pastilles d’alerte. |
| Lieux, point sur la carte et heure | Recherche haute, catégories permanentes et horloge étendue | Titre centré, champ arrondi, choix sur carte, catégories illustrées et date et heure compactes. |
| Itinéraires et détail | Options défilantes, alerte après le tri, marge sous les actions | Alerte avec ligne avant le sélecteur, titre sur deux lignes si besoin, arrivée avec destination et actions au-dessus des onglets. |
| Guidage, correspondances et arrêts | Carte dans une page verticale, arrêt du guidage par la croix | Carte en fond, marche en pointillé bleu, tracé lumineux, pastille de la rame, consigne en haut, prochain arrêt dépliable, panneau inférieur pour les détails. La croix réduit le guidage. La fin du trajet se commande dans le panneau. |
| Partage, sécurité, corrections et diagnostic | Boîtes de dialogue ou grands titres à gauche | Pages secondaires à titre centré et boutons de fermeture. Les confirmations sensibles restent explicites. |
| Carte, fiche véhicule et arrêts | Barre inférieure opaque et commandes dispersées | Carte de bord à bord, menu 2D ou 3D avec zoom et éclairage, fiche de ligne avec ponctualité, estimation, progression et arrêts. |
| Trafic, détails et signalements | Cartes séparées, couleur neutre, recherche parfois absente | Groupes de lignes, état coloré et précisions. Recherche conservée sur les lignes déjà chargées si le flux détaillé est absent. |
| Historique, validation, relevé et descente | Plusieurs boutons défilants, mois décentré, comparaison masquée | Boutons document et titre de transport en haut, mois centré, coût par trajet pour les forfaits, comparaison et bilan carbone. Un appui sur le trajet ouvre sa fiche. |
| Statistiques | Résumé unique et codes de ligne uniformes | Sélecteur de période, six indicateurs, couleurs des lignes empruntées, emplacements en pointillé, records et rythme. Les indicateurs passent sur une colonne avec les grandes polices. |
| Pass, bilan, style, accès et cadeaux | Grande bannière et boutons séparés | Entrée compacte, ticket avec talon perforé, dégradé et trois onglets. Départs par heure, comparaison par jour de semaine, séries et durées mesurées. Les trente icônes sont rangées par couleur. Le compte conserve la gestion des cadeaux. |
| Profil, jumelage, réglages, alertes et licences | Listes de réglages et choix de langues ouverts en permanence | Avatar, groupes, sélecteur de langue repliable et accès direct aux options de test. |

Les polices et pictogrammes système, les autorisations, les calendriers, le sélecteur d’heure, la feuille de partage et les confirmations utilisent les composants Android. Le jumelage, le clavier et la taille de texte peuvent modifier la hauteur des vues. L’éclairage et les véhicules de la carte dépendent des données du moment.

## Utilisation et confidentialité

- Dans **Guidage**, ouvrez **Détail du trajet** ou faites glisser la poignée vers le haut, puis faites défiler horizontalement les actions pour trouver **Diagnostic**. Démarrez un enregistrement pendant un trajet réel. Les données restent dans le profil local jusqu’à un envoi ou un export demandé. Elles contiennent des informations privées. Les fichiers sont consultables depuis **Réglages › Enregistrements de diagnostic**.
- Sur la carte d’un trajet, agrandissez la vue pour accéder au relief et au suivi. Les modèles apparaissent à fort grossissement. Les positions estimées sont signalées.
- La saisie Navigo consigne un passage dans l’historique. Elle ne crée ni titre de transport ni validation auprès du transporteur.
- Le Pass est débloqué localement pour les essais. L’APK privé ne facture rien et ne change aucun droit du compte sur iPhone.

## Écarts entre les plateformes

- Le jumelage avec un iPhone remplace la connexion Apple native. Les abonnements StoreKit et la gestion de l’abonnement Apple restent sur iPhone.
- Les notifications Android assurent le suivi en arrière-plan. Les Live Activities, la Dynamic Island et les notifications APNs sont propres à Apple. Les alertes du compte se chargent à l’ouverture et à la reconnexion. Pour recevoir des alertes après fermeture, activez **Réglages › Vérifier mes alertes en arrière-plan**. Le téléphone consulte le compte environ toutes les quinze minutes, avec un délai possible selon la connexion et les restrictions de batterie d’Android. La déconnexion du compte arrête cette vérification.
- L’import automatique des passages par Apple Wallet et Raccourcis reste sur iPhone. Les données synchronisées et la saisie manuelle permettent de tenir l’historique sur Android.
- Les statistiques facultatives mesurent uniquement les durées et le nombre de visites par écran sur ce téléphone. Elles restent locales. Le serveur distingue les canaux App Store et TestFlight uniquement.
- Les mesures disponibles dépendent des capteurs du téléphone. Les annonces hors ligne utilisent les voix installées sur Android. Les rendus des cartes et les animations peuvent différer.
- Les fonctions internes de préparation des captures App Store, les outils de publication et les statistiques d’administration du serveur ne font pas partie de l’APK.

## Vérification

Depuis le répertoire `android`, exécuter `./gradlew :core:test :app:lintDebug :app:assembleDebug`. La variante privée connectée est construite et transférée suivant le [guide du dépôt](../README.md#android). Pour tester une mise à jour, installer le nouvel APK signé par-dessus le précédent sans désinstaller l’application.

Pour vérifier le changement de langue, refuser la localisation à la première ouverture, puis ouvrir **Réglages › Pass Réseau › Style**. Activer et désactiver **Français fun**. Les textes doivent changer sur place, sans relancer la demande de localisation. Fermer le Pass doit ramener aux réglages.
