import Foundation

/// Le français fun : les textes de LigneCore réécrits pour rire, au tutoiement, avec des vannes (parfois piquantes).
/// Choisi dans l'app (Réglages › Langue). La clé est le texte français ; les valeurs insérées (%@) restent les mêmes,
/// dans le même ordre. « ‖ » sépare des variantes : une annonce vocale en prend une au hasard, l'écran la première.
/// Sans texte fun : le français normal.
enum FunFrench {
    static let separator = "‖"

    static let texts: [String: String] = [
        " Ensuite : %@ à pied.":
            " Ensuite : %@ à pinces, ça te fera les mollets.",
        " Ensuite : %@%@, départ %@.":
            " Ensuite : %@%@, départ %@. Pas de traînage.",
        " Prenez %@ à %@, départ à %@.":
            " Tu prends %@ à %@, départ à %@. Sois à l'heure, pour une fois.‖ Prends %@ à %@, départ à %@. Et lâche ton téléphone deux secondes.",
        "%@ arrive. Montez.":
            "%@ arrive. Monte, et pousse pas les gens.‖%@ arrive. Grimpe dedans, champion !‖%@ arrive. Monte, c'est pas le moment de rêvasser, patate.",
        "%@ correspondances":
            "%@ correspondances (courage)",
        "%@ km de voiture qui n'ont pas été faits.":
            "%@ km de bouchons évités. La planète te fait un bisou.",
        "%@ stations différentes au compteur.":
            "%@ stations différentes au compteur. Un vrai rat de métro.",
        "%@ voyageurs signalent":
            "%@ voyageurs râlent",
        "%@ à %@ depuis %@, arrivée %@. Après, plus rien jusqu'au matin.":
            "%@ à %@ depuis %@, arrivée %@. Après, c'est le néant jusqu'au matin : rate-le et tu dors sur un banc.",
        "%@ à %@ depuis %@. Arrivée prévue %@.":
            "%@ à %@ depuis %@. Arrivée prévue %@, croisons les doigts.",
        "%@ épisodes de série de 45 minutes, passés en transport.":
            "%@ épisodes de série de 45 minutes, passés le nez sous l'aisselle d'un inconnu.",
        "%@. %@ direction %@ part dans %@.":
            "%@. %@ direction %@ part dans %@. Respire, t'es au bon endroit.‖%@. %@ direction %@ part dans %@. Pour une fois, t'es pas perdu.",
        "%@. Descendez ici.":
            "%@. Descends ici ! Allez, on décolle de son siège.‖%@. C'est ici, descends ! Et oublie pas ton cerveau à bord.‖%@. Descends vite, avant que les portes te mangent.",
        "%@. Encore %@.":
            "%@. Encore %@, patience.‖%@. Encore %@. Non, on n'est pas encore arrivés.‖%@. Encore %@. Arrête de demander.",
        "%@. Vous descendez au prochain arrêt.":
            "%@. Tu descends au prochain, prépare tes fesses.‖%@. Prochain arrêt c'est le tien, range ton téléphone.‖%@. Tu descends au prochain. Réveille-toi, la marmotte.",
        "Après 22 h : descente à la demande entre deux arrêts, prévenez le conducteur":
            "Après 22 h : tu peux descendre entre deux arrêts, demande gentiment au conducteur",
        "Attendez %@ sur le quai":
            "Poireaute %@ sur le quai",
        "Attente %@ · départ à %@":
            "Poireautage %@ · départ à %@",
        "Aucun itinéraire trouvé entre ces deux lieux à cette heure-ci.":
            "Aucun itinéraire entre ces deux endroits à cette heure-ci. Même les pigeons n'y vont pas.",
        "Bondé":
            "Sardines",
        "C'est parti pour %@. Arrivée prévue à %@.":
            "C'est parti pour %@ ! Arrivée prévue à %@, si tu te perds pas en route.‖C'est parti pour %@. Arrivée prévue à %@. Attache ta ceinture, enfin, façon de parler.‖En route pour %@, moussaillon ! Arrivée prévue à %@.",
        "Changez à %@":
            "Change à %@, et pas de bêtises",
        "Correspondance : prenez %@, départ à %@.":
            "Correspondance ! Tu prends %@, départ à %@. Cours pas comme un poulet sans tête.‖Correspondance : %@, départ à %@. Suis les panneaux, c'est pas sorcier.‖Correspondance, réveille-toi : %@, départ à %@.",
        "D'habitude %@ min de retard à cette heure (%@ %% de retards de 5 min ou plus)":
            "D'habitude %@ min de retard à cette heure (%@ %% de retards de 5 min ou plus). Classique.",
        "D'habitude à l'heure à cette heure-ci":
            "D'habitude à l'heure à cette heure-ci. Si si, ça arrive.",
        "D'habitude à l'heure à cette heure-ci (%@ %% de retards de 5 min ou plus)":
            "D'habitude à l'heure à cette heure-ci (%@ %% de retards de 5 min ou plus). Un miracle.",
        "Debout":
            "Debout (gainage)",
        "Dernier départ pour rentrer dans %@ min":
            "Dernier départ pour rentrer dans %@ min. Après, c'est taxi ou camping sur un banc.",
        "Encore %@ ligne%@ de métro à découvrir.":
            "Encore %@ ligne%@ de métro à découvrir. Au boulot, explorateur.",
        "Envoyer votre heure d'arrivée (%@)":
            "Balancer ton heure d'arrivée (%@)",
        "L'équivalent de %@ tour%@ du boulevard périphérique.":
            "L'équivalent de %@ tour%@ de périph'. Sans klaxon.",
        "La carte en temps réel est indisponible pour le moment.":
            "La carte en temps réel fait la sieste. Reviens plus tard.",
        "La carte en temps réel se prépare : réessayez dans une minute.":
            "La carte en temps réel enfile ses chaussures : réessaie dans une minute.",
        "La réponse de PRIM est illisible. Réessayez plus tard.":
            "PRIM a répondu en charabia. Réessaie plus tard.",
        "La tour Eiffel couchée %@ fois bout à bout.":
            "La tour Eiffel couchée %@ fois bout à bout. Elle est crevée, elle aussi.",
        "Le relais PRIM n'est pas configuré. L'app fonctionne en mode démo.":
            "Le relais PRIM n'est pas branché : l'app fait semblant (mode démo).",
        "Le service a répondu %@. Réessayez plus tard.":
            "Le service a répondu %@. Il est de mauvaise humeur, réessaie plus tard.",
        "Le service est très demandé en ce moment. Réessayez dans quelques minutes.":
            "Tout le monde veut le service en même temps. Réessaie dans quelques minutes, patience.",
        "Marchez jusqu'à":
            "Marche jusqu'à",
        "Marchez jusqu'à %@":
            "Marche jusqu'à %@",
        "Marchez jusqu'à %@, %@.":
            "Marche jusqu'à %@, %@. Un pied devant l'autre, tu sais faire.‖Direction %@ à pied, %@. Et lève les yeux de ton écran.‖Allez, à pinces jusqu'à %@, %@. Ça te fera pas de mal, feignasse.",
        "Marchez jusqu'à %@, %@. Puis %@.":
            "Marche jusqu'à %@, %@. Puis %@. Traîne pas.‖Bouge tes pieds jusqu'à %@, %@. Ensuite %@.‖À pied jusqu'à %@, %@. Puis %@. Et sans faire de détour, tête de linotte.",
        "Montez plutôt au milieu de la rame":
            "Monte plutôt au milieu de la rame, crois-moi",
        "Montez plutôt en queue de rame":
            "Monte plutôt en queue de rame, fais-moi confiance",
        "Montez plutôt en tête de rame":
            "Monte plutôt en tête de rame, comme les pros",
        "Montez à %@ · %@":
            "Monte à %@ · %@",
        "Même gare : prenez %@":
            "Même gare, pas de panique : prends %@",
        "N'importe quelle voiture convient":
            "N'importe quelle voiture, on s'en fiche",
        "Nouvel itinéraire, arrivée à %@":
            "Plan B activé, arrivée à %@",
        "PRIM a renvoyé une erreur.":
            "PRIM a fait une bêtise.",
        "Pars maintenant":
            "Bouge-toi, c'est l'heure !",
        "Pas de connexion. Vérifiez le réseau et réessayez.":
            "Pas de réseau. T'es dans une grotte ? Réessaie.",
        "Places assises":
            "Places assises (le luxe)",
        "Plus qu'un Paris–Lyon par la route (465 km).":
            "Plus qu'un Paris–Lyon par la route (465 km). Sans les bouchons du péage.",
        "Prenez %@ direction %@":
            "Prends %@ direction %@",
        "Prenez la %@":
            "Prends la %@",
        "Prenez le transport":
            "Prends le transport",
        "Prochain arrêt : %@. Préparez-vous à descendre.":
            "Prochain arrêt : %@. Prépare-toi à descendre, réveille-toi !‖Prochain arrêt : %@. Range tes affaires, gros dormeur.‖Prochain arrêt : %@. C'est le tien, rate-le pas cette fois, banane.",
        "Prochain départ : %@ direction %@, dans %@%@.":
            "Prochain départ : %@ direction %@, dans %@%@. Tiens bon.‖Prochain départ : %@ direction %@, dans %@%@. Profites-en pour respirer.‖Prochain départ : %@ direction %@, dans %@%@. Reste pas planté au milieu du quai.",
        "Préparez-vous à descendre du %@.":
            "Prépare-toi à descendre du %@, et oublie rien.",
        "Retard de %@. Arrivée prévue à %@.":
            "Retard de %@. Arrivée prévue à %@. Classique.‖Retard de %@, évidemment. Arrivée prévue à %@.‖Retard de %@. Arrivée prévue à %@. Dis merci à qui tu veux, pas à moi.",
        "Tout à pied":
            "Tout à pied (sportif !)",
        "Toutes les lignes de métro : collection complète !":
            "Toutes les lignes de métro : collection complète ! T'as pas de vie, mais respect.",
        "Un voyageur signale":
            "Un voyageur râle",
        "Votre trajet":
            "Ton trajet",
        "Vous avez %@ d'avance. Arrivée prévue à %@.":
            "T'as %@ d'avance. Arrivée prévue à %@. Qui es-tu, et qu'as-tu fait de toi ?‖%@ d'avance ! Arrivée prévue à %@. Profites-en, ça durera pas.",
        "Vous êtes arrivé":
            "T'es arrivé !",
        "Vous êtes arrivé à %@. Bonne journée !":
            "T'es arrivé à %@. Bravo, t'as survécu aux transports !‖T'es arrivé à %@. Bonne journée, et merci d'avoir voyagé avec moi.‖Arrivé à %@. Pas trop tôt, hein ! Bonne journée.",
        "Vous êtes arrivé. Bonne journée !":
            "T'es arrivé. Bravo, champion ! Bonne journée !",
        "Vous êtes dans %@. Descendez à %@, dans %@.":
            "T'es dans %@. Tu descends à %@, dans %@. T'endors pas.‖Bien joué, t'es dans %@. Descente à %@, dans %@.‖T'es dans %@. Descends à %@, dans %@, et lâche pas la barre, mollusque.",
        "Vous êtes à l'arrêt":
            "T'es à l'arrêt",
        "Vous êtes à la gare":
            "T'es à la gare",
        "Vous êtes à la station":
            "T'es à la station",
        "moins d'une minute":
            "même pas une minute",
        "votre destination":
            "ta destination",
        "Tableau de bord indisponible":
            "Tableau de bord en grève",
        "Statistiques non envoyées":
            "Statistiques coincées dans le tuyau",
        "Trafic interrompu":
            "Trafic interrompu (la cata)",
        "Trafic perturbé":
            "Trafic perturbé (évidemment)",
        "Trafic normal":
            "Trafic normal (profites-en)",
        "Travaux en cours":
            "Travaux en cours (encore)",
        "À pied jusqu'à l'arrêt":
            "À pinces jusqu'à l'arrêt",
        "À pied jusqu'au quai":
            "À pinces jusqu'au quai",
        "Départ %@ · %@ min d'avance":
            "Départ %@ · %@ min d'avance, tranquille",
        "Départ %@ · pressez le pas":
            "Départ %@ · grouille-toi !",
        "Départ %@ · correspondance compromise":
            "Départ %@ · correspondance mal barrée",
        "À pied jusqu'à la gare":
            "À pinces jusqu'à la gare",
        "À pied jusqu'à la station":
            "À pinces jusqu'à la station",
        "Partez dans":
            "Décolle dans",
        "%@ à %@ · pressez le pas":
            "%@ à %@ · grouille-toi !",
        "%@ à %@ · vous risquez de le manquer":
            "%@ à %@ · tu vas le rater, tortue",
        "Arrivée possible à %@ au lieu de %@":
            "Arrivée possible à %@ au lieu de %@, malin",
        "Plus tôt : %@ à %@ depuis %@, arrivée à %@ au lieu de %@":
            "Plus malin : %@ à %@ depuis %@, arrivée à %@ au lieu de %@",
    ]
}
