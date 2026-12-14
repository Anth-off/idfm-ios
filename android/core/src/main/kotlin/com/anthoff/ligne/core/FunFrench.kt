package com.anthoff.ligne.core

// Fichier écrit par un script à partir de Packages/LigneCore/Sources/LigneCore/FunFrench.swift : les mêmes textes
// sur iPhone et sur Android (FunFrenchTest vérifie qu'ils restent identiques).

/**
 * Le français fun : les textes du cœur réécrits pour rire, au tutoiement, avec des vannes (parfois piquantes).
 * Choisi dans l'app (Réglages › Langue). La clé est le texte français ; les valeurs insérées (%@) restent les mêmes,
 * dans le même ordre. « ‖ » sépare des variantes : une annonce vocale en prend une au hasard, l'écran la première.
 * Sans texte fun : le français normal.
 */
object FunFrench {
    const val separator = "‖"

    val texts: Map<String, String> = mapOf(
        " Ensuite : %@ à pied." to
            " Ensuite : %@ à pinces, ça te fera les mollets.",
        " Ensuite : %@%@, départ %@." to
            " Ensuite : %@%@, départ %@. Pas de traînage.",
        " Prenez %@ à %@, départ à %@." to
            " Tu prends %@ à %@, départ à %@. Sois à l'heure, pour une fois.‖ Prends %@ à %@, départ à %@. Et lâche ton téléphone deux secondes.",
        "%@ arrive. Montez." to
            "%@ arrive. Monte, et pousse pas les gens.‖%@ arrive. Grimpe dedans, champion !‖%@ arrive. Monte, c'est pas le moment de rêvasser, patate.",
        "%@ correspondances" to
            "%@ correspondances (courage)",
        "%@ km de voiture qui n'ont pas été faits." to
            "%@ km de bouchons évités. La planète te fait un bisou.",
        "%@ stations différentes au compteur." to
            "%@ stations différentes au compteur. Un vrai rat de métro.",
        "%@ voyageurs signalent" to
            "%@ voyageurs râlent",
        "%@ à %@ depuis %@, arrivée %@. Après, plus rien jusqu'au matin." to
            "%@ à %@ depuis %@, arrivée %@. Après, c'est le néant jusqu'au matin : rate-le et tu dors sur un banc.",
        "%@ à %@ depuis %@. Arrivée prévue %@." to
            "%@ à %@ depuis %@. Arrivée prévue %@, croisons les doigts.",
        "%@ épisodes de série de 45 minutes, passés en transport." to
            "%@ épisodes de série de 45 minutes, passés le nez sous l'aisselle d'un inconnu.",
        "%@. %@ direction %@ part dans %@." to
            "%@. %@ direction %@ part dans %@. Respire, t'es au bon endroit.‖%@. %@ direction %@ part dans %@. Pour une fois, t'es pas perdu.",
        "%@. Descendez ici." to
            "%@. Descends ici ! Allez, on décolle de son siège.‖%@. C'est ici, descends ! Et oublie pas ton cerveau à bord.‖%@. Descends vite, avant que les portes te mangent.",
        "%@. Encore %@." to
            "%@. Encore %@, patience.‖%@. Encore %@. Non, on n'est pas encore arrivés.‖%@. Encore %@. Arrête de demander.",
        "%@. Vous descendez au prochain arrêt." to
            "%@. Tu descends au prochain, prépare tes fesses.‖%@. Prochain arrêt c'est le tien, range ton téléphone.‖%@. Tu descends au prochain. Réveille-toi, la marmotte.",
        "Après 22 h : descente à la demande entre deux arrêts, prévenez le conducteur" to
            "Après 22 h : tu peux descendre entre deux arrêts, demande gentiment au conducteur",
        "Attendez %@ sur le quai" to
            "Poireaute %@ sur le quai",
        "Attente %@ · départ à %@" to
            "Poireautage %@ · départ à %@",
        "Aucun itinéraire trouvé entre ces deux lieux à cette heure-ci." to
            "Aucun itinéraire entre ces deux endroits à cette heure-ci. Même les pigeons n'y vont pas.",
        "Bondé" to
            "Sardines",
        "C'est parti pour %@. Arrivée prévue à %@." to
            "C'est parti pour %@ ! Arrivée prévue à %@, si tu te perds pas en route.‖C'est parti pour %@. Arrivée prévue à %@. Attache ta ceinture, enfin, façon de parler.‖En route pour %@, moussaillon ! Arrivée prévue à %@.",
        "Changez à %@" to
            "Change à %@, et pas de bêtises",
        "Correspondance : prenez %@, départ à %@." to
            "Correspondance ! Tu prends %@, départ à %@. Cours pas comme un poulet sans tête.‖Correspondance : %@, départ à %@. Suis les panneaux, c'est pas sorcier.‖Correspondance, réveille-toi : %@, départ à %@.",
        "D'habitude %@ min de retard à cette heure (%@ %% de retards de 5 min ou plus)" to
            "D'habitude %@ min de retard à cette heure (%@ %% de retards de 5 min ou plus). Classique.",
        "D'habitude à l'heure à cette heure-ci" to
            "D'habitude à l'heure à cette heure-ci. Si si, ça arrive.",
        "D'habitude à l'heure à cette heure-ci (%@ %% de retards de 5 min ou plus)" to
            "D'habitude à l'heure à cette heure-ci (%@ %% de retards de 5 min ou plus). Un miracle.",
        "Debout" to
            "Debout (gainage)",
        "Dernier départ pour rentrer dans %@ min" to
            "Dernier départ pour rentrer dans %@ min. Après, c'est taxi ou camping sur un banc.",
        "Encore %@ ligne%@ de métro à découvrir." to
            "Encore %@ ligne%@ de métro à découvrir. Au boulot, explorateur.",
        "Envoyer votre heure d'arrivée (%@)" to
            "Balancer ton heure d'arrivée (%@)",
        "L'équivalent de %@ tour%@ du boulevard périphérique." to
            "L'équivalent de %@ tour%@ de périph'. Sans klaxon.",
        "La carte en temps réel est indisponible pour le moment." to
            "La carte en temps réel fait la sieste. Reviens plus tard.",
        "La carte en temps réel se prépare : réessayez dans une minute." to
            "La carte en temps réel enfile ses chaussures : réessaie dans une minute.",
        "La réponse de PRIM est illisible. Réessayez plus tard." to
            "PRIM a répondu en charabia. Réessaie plus tard.",
        "La tour Eiffel couchée %@ fois bout à bout." to
            "La tour Eiffel couchée %@ fois bout à bout. Elle est crevée, elle aussi.",
        "Le relais PRIM n'est pas configuré. L'app fonctionne en mode démo." to
            "Le relais PRIM n'est pas branché : l'app fait semblant (mode démo).",
        "Le service a répondu %@. Réessayez plus tard." to
            "Le service a répondu %@. Il est de mauvaise humeur, réessaie plus tard.",
        "Le service est très demandé en ce moment. Réessayez dans quelques minutes." to
            "Tout le monde veut le service en même temps. Réessaie dans quelques minutes, patience.",
        "Marchez jusqu'à" to
            "Marche jusqu'à",
        "Marchez jusqu'à %@" to
            "Marche jusqu'à %@",
        "Marchez jusqu'à %@, %@." to
            "Marche jusqu'à %@, %@. Un pied devant l'autre, tu sais faire.‖Direction %@ à pied, %@. Et lève les yeux de ton écran.‖Allez, à pinces jusqu'à %@, %@. Ça te fera pas de mal, feignasse.",
        "Marchez jusqu'à %@, %@. Puis %@." to
            "Marche jusqu'à %@, %@. Puis %@. Traîne pas.‖Bouge tes pieds jusqu'à %@, %@. Ensuite %@.‖À pied jusqu'à %@, %@. Puis %@. Et sans faire de détour, tête de linotte.",
        "Montez plutôt au milieu de la rame" to
            "Monte plutôt au milieu de la rame, crois-moi",
        "Montez plutôt en queue de rame" to
            "Monte plutôt en queue de rame, fais-moi confiance",
        "Montez plutôt en tête de rame" to
            "Monte plutôt en tête de rame, comme les pros",
        "Montez à %@ · %@" to
            "Monte à %@ · %@",
        "Même gare : prenez %@" to
            "Même gare, pas de panique : prends %@",
        "N'importe quelle voiture convient" to
            "N'importe quelle voiture, on s'en fiche",
        "Nouvel itinéraire, arrivée à %@" to
            "Plan B activé, arrivée à %@",
        "PRIM a renvoyé une erreur." to
            "PRIM a fait une bêtise.",
        "Pars maintenant" to
            "Bouge-toi, c'est l'heure !",
        "Pas de connexion. Vérifiez le réseau et réessayez." to
            "Pas de réseau. T'es dans une grotte ? Réessaie.",
        "Places assises" to
            "Places assises (le luxe)",
        "Plus qu'un Paris–Lyon par la route (465 km)." to
            "Plus qu'un Paris–Lyon par la route (465 km). Sans les bouchons du péage.",
        "Prenez %@ direction %@" to
            "Prends %@ direction %@",
        "Prenez la %@" to
            "Prends la %@",
        "Prenez le transport" to
            "Prends le transport",
        "Prochain arrêt : %@. Préparez-vous à descendre." to
            "Prochain arrêt : %@. Prépare-toi à descendre, réveille-toi !‖Prochain arrêt : %@. Range tes affaires, gros dormeur.‖Prochain arrêt : %@. C'est le tien, rate-le pas cette fois, banane.",
        "Prochain départ : %@ direction %@, dans %@%@." to
            "Prochain départ : %@ direction %@, dans %@%@. Tiens bon.‖Prochain départ : %@ direction %@, dans %@%@. Profites-en pour respirer.‖Prochain départ : %@ direction %@, dans %@%@. Reste pas planté au milieu du quai.",
        "Préparez-vous à descendre du %@." to
            "Prépare-toi à descendre du %@, et oublie rien.",
        "Retard de %@. Arrivée prévue à %@." to
            "Retard de %@. Arrivée prévue à %@. Classique.‖Retard de %@, évidemment. Arrivée prévue à %@.‖Retard de %@. Arrivée prévue à %@. Dis merci à qui tu veux, pas à moi.",
        "Tout à pied" to
            "Tout à pied (sportif !)",
        "Toutes les lignes de métro : collection complète !" to
            "Toutes les lignes de métro : collection complète ! T'as pas de vie, mais respect.",
        "Un voyageur signale" to
            "Un voyageur râle",
        "Votre trajet" to
            "Ton trajet",
        "Vous avez %@ d'avance. Arrivée prévue à %@." to
            "T'as %@ d'avance. Arrivée prévue à %@. Qui es-tu, et qu'as-tu fait de toi ?‖%@ d'avance ! Arrivée prévue à %@. Profites-en, ça durera pas.",
        "Vous êtes arrivé" to
            "T'es arrivé !",
        "Vous êtes arrivé à %@. Bonne journée !" to
            "T'es arrivé à %@. Bravo, t'as survécu aux transports !‖T'es arrivé à %@. Bonne journée, et merci d'avoir voyagé avec moi.‖Arrivé à %@. Pas trop tôt, hein ! Bonne journée.",
        "Vous êtes arrivé. Bonne journée !" to
            "T'es arrivé. Bravo, champion ! Bonne journée !",
        "Vous êtes dans %@. Descendez à %@, dans %@." to
            "T'es dans %@. Tu descends à %@, dans %@. T'endors pas.‖Bien joué, t'es dans %@. Descente à %@, dans %@.‖T'es dans %@. Descends à %@, dans %@, et lâche pas la barre, mollusque.",
        "Vous êtes à l'arrêt" to
            "T'es à l'arrêt",
        "Vous êtes à la gare" to
            "T'es à la gare",
        "Vous êtes à la station" to
            "T'es à la station",
        "moins d'une minute" to
            "même pas une minute",
        "votre destination" to
            "ta destination",
        "Tableau de bord indisponible" to
            "Tableau de bord en grève",
        "Statistiques non envoyées" to
            "Statistiques coincées dans le tuyau",
        "Trafic interrompu" to
            "Trafic interrompu (la cata)",
        "Trafic perturbé" to
            "Trafic perturbé (évidemment)",
        "Trafic normal" to
            "Trafic normal (profites-en)",
        "Travaux en cours" to
            "Travaux en cours (encore)",
        "À pied jusqu'à l'arrêt" to
            "À pinces jusqu'à l'arrêt",
        "À pied jusqu'au quai" to
            "À pinces jusqu'au quai",
        "Départ %@ · %@ min d'avance" to
            "Départ %@ · %@ min d'avance, tranquille",
        "Départ %@ · pressez le pas" to
            "Départ %@ · grouille-toi !",
        "Départ %@ · correspondance compromise" to
            "Départ %@ · correspondance mal barrée",
        "À pied jusqu'à la gare" to
            "À pinces jusqu'à la gare",
        "À pied jusqu'à la station" to
            "À pinces jusqu'à la station",
        "Partez dans" to
            "Décolle dans",
        "%@ à %@ · pressez le pas" to
            "%@ à %@ · grouille-toi !",
        "%@ à %@ · vous risquez de le manquer" to
            "%@ à %@ · tu vas le rater, tortue",
        "Arrivée possible à %@ au lieu de %@" to
            "Arrivée possible à %@ au lieu de %@, malin",
        "Plus tôt : %@ à %@ depuis %@, arrivée à %@ au lieu de %@" to
            "Plus malin : %@ à %@ depuis %@, arrivée à %@ au lieu de %@",
    )
}
