import LigneCore
import SwiftUI
import UIKit

/// Onglet Réglages : source des données, localisation, à propos.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @AppStorage(GuidanceSession.senderKey) private var senderName = ""
    // Coché par défaut : la position de la rame aide les autres voyageurs, sauf si on le décoche.
    @AppStorage(CrowdSharing.enabledKey) private var crowdSharing = CrowdSharing.enabledByDefault
    // Même clé que UsageStats (LigneCore) : acceptées par défaut, anonymes.
    @AppStorage("stats.enabled") private var statsEnabled = true
    @State private var showSafety = false
    @AppStorage(WelcomeView.seenKey) private var welcomeSeen = true
    @AppStorage(WhatsNewView.seenKey) private var whatsNewSeen = ""
    @State private var showProfile = false
    @AppStorage(AlertSettings.enabledKey) private var alertsEnabled = true
    @AppStorage(AlertSettings.departureKey) private var departureReminder = false
    @AppStorage(AlertSettings.weekendKey) private var weekendWorks = true
    @AppStorage(AlertSettings.strikesKey) private var strikes = true
    @AppStorage(Haptic.enabledKey) private var haptics = true
    @State private var showFunPass = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Button { showProfile = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: model.account.isSignedIn ? "person.crop.circle.fill.badge.checkmark" : "person.crop.circle")
                            .font(.system(size: 28))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(model.account.isSignedIn ? Theme.live : Theme.text)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.account.user?.name ?? (model.account.isSignedIn ? String(localized: "Mon profil") : String(localized: "Se connecter avec Apple")))
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.text)
                            Text(model.account.isSignedIn ? String(localized: "Lieux, favoris, trajets et habitudes sauvegardés") : String(localized: "Retrouvez vos lieux, favoris et trajets partout"))
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.muted)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.faint)
                    }
                }
            } header: {
                Text("Compte")
            }

            Section { PassEntry() }

            // Outils de test : la source des données, le relais et « Forcer le mode démo » ne sont pas dans la version
            // App Store.
            #if OUTILS || DEBUG
            Section {
                HStack {
                    Text("Source")
                    Spacer()
                    Text(model.isDemo ? String(localized: "Démo hors ligne") : String(localized: "PRIM · temps réel"))
                        .foregroundStyle(model.isDemo ? Theme.warning : Theme.live)
                }
                if model.config.hasLiveData {
                    switch model.config.source {
                    case .proxy(let url, _):
                        LabeledContent("Relais", value: url.host() ?? url.absoluteString)
                    default:
                        LabeledContent("Connexion", value: String(localized: "PRIM en direct"))
                    }
                    Toggle("Forcer le mode démo", isOn: $model.forceDemo)
                        .accessibilityIdentifier("diagnostics.demo.toggle")
                } else {
                    Text("Cette version n'a pas d'accès PRIM : l'app montre un trajet enregistré, Oberkampf → La Défense, en accéléré.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                }
            } header: {
                Text("Données")
            } footer: {
                Text("En mode démo, le guidage avance \(Int(GuidanceSession.demoSpeed)) fois plus vite que la réalité.")
            }
            #endif

            Section {
                Toggle("Perturbations sur mes trajets habituels", isOn: $alertsEnabled)
                Toggle("Rappel avant mon départ habituel", isOn: $departureReminder)
                Toggle("Travaux du week-end (le jeudi soir)", isOn: $weekendWorks)
                Toggle("Grèves (la veille au soir)", isOn: $strikes)
                Toggle("Rendez-vous du Calendrier", isOn: Binding(
                    get: { model.calendar.isEnabled },
                    set: { on in
                        if on { Task { await model.calendar.enable() } } else { model.calendar.disable() }
                    }
                ))
            } header: {
                Text("Alertes")
            } footer: {
                Text(model.account.isSignedIn
                     ? String(localized: "D'après vos trajets habituels (au moins deux fois le même trajet) : l'app vous prévient dans l'heure avant votre départ en cas de perturbation ou de signalement des voyageurs. Le Calendrier reste sur l'iPhone : il sert à vous dire quand partir.")
                     : String(localized: "Les alertes sur vos trajets habituels demandent un compte (Profil › Se connecter avec Apple). Le Calendrier, lui, marche sans compte."))
            }
            .onChange(of: alertsEnabled) { _, _ in Task { await model.account.sync() } }
            .onChange(of: departureReminder) { _, _ in Task { await model.account.sync() } }
            .onChange(of: weekendWorks) { _, _ in Task { await model.account.sync() } }
            .onChange(of: strikes) { _, _ in Task { await model.account.sync() } }

            Section {
                TextField("Votre prénom", text: $senderName)
                    .textContentType(.givenName)
                    .autocorrectionDisabled()
            } header: {
                Text("Partage de trajet")
            } footer: {
                Text(model.shareClient == nil
                     ? String(localized: "Le partage envoie un résumé par SMS. Le suivi en direct sur une page web demande le relais Cloudflare.")
                     : String(localized: "Affiché sur la page que suivent vos proches. Le lien expire tout seul après le trajet."))
            }

            Section {
                Picker("Langue de l'app", selection: Binding(
                    get: { model.networkPass.displayedLanguage },
                    set: { model.networkPass.chooseLanguage($0) }
                )) {
                    Text("Comme l'iPhone").tag("")
                    ForEach(AppLanguage.choices) { choice in
                        if model.networkPass.unlocked || !L10n.isFunIdentifier(choice.id) {
                            Text(verbatim: choice.name).tag(choice.id)
                        }
                    }
                }
                if !model.networkPass.unlocked {
                    Button {
                        model.networkPass.page = .style
                        showFunPass = true
                    } label: {
                        Label("Français fun · Pass Réseau", systemImage: "lock.fill")
                    }
                    .fullScreenCover(isPresented: $showFunPass) { PassView() }
                }
                if model.networkPass.needsLanguageRestart {
                    Label("Pour changer de langue, fermez l'app (balayez-la vers le haut dans le sélecteur d'apps), puis rouvrez-la.",
                          systemImage: "arrow.clockwise")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.warning)
                }
            } header: {
                Text("Langue")
            } footer: {
                Text("Français fun : tutoiement, vannes et annonces vocales qui chambrent, parfois un brin insolentes. Les SMS envoyés à vos proches et l'aide en cas de danger restent en français normal.")
            }

            Section {
                Toggle("Annonces vocales", isOn: Binding(get: { model.voice.isEnabled }, set: { model.voice.isEnabled = $0 }))
                Picker("Voix", selection: Binding(
                    get: { model.voice.selection },
                    set: { model.voice.chosenVoiceID = $0 }
                )) {
                    Text(model.voice.automaticLabel).tag("")
                    ForEach(model.voice.onlineVoices, id: \.self) { voice in
                        Text(VoiceGuide.describe(voice)).tag(VoiceGuide.onlinePrefix + voice.rawValue)
                    }
                    ForEach(model.voice.voices, id: \.identifier) { voice in
                        Text(VoiceGuide.describe(voice, withRegion: true)).tag(voice.identifier)
                    }
                }
                .disabled(!model.voice.isEnabled)
                if !model.voice.hasNaturalVoice && model.voice.onlineVoices.isEmpty {
                    Text("Aucune voix réaliste (premium) en \(L10n.locale.localizedString(forLanguageCode: L10n.language) ?? L10n.language) sur cet iPhone pour l'instant : elle sera choisie toute seule dès qu'elle sera téléchargée.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                }
                Button("Écouter un exemple") {
                    model.voice.sample(String(localized: "Prochain arrêt : Châtelet - Les Halles. Préparez-vous à descendre."))
                }
                .disabled(!model.voice.isEnabled)
            } header: {
                Text("Guidage vocal")
            } footer: {
                if model.voice.onlineVoices.isEmpty {
                    Text("Les consignes sont dites à voix haute : la ligne à prendre, le quai, la rame qui arrive, les arrêts avant la descente, les retards. La musique baisse le temps de l'annonce. Rien n'est dit pendant un appel. Pour une voix plus naturelle, téléchargez une voix française « premium » dans Réglages › Accessibilité › Contenu énoncé › Voix.")
                } else {
                    Text("Les consignes sont dites à voix haute : la ligne à prendre, le quai, la rame qui arrive, les arrêts avant la descente, les retards. La musique baisse le temps de l'annonce. Rien n'est dit pendant un appel. Voix naturelle : les annonces du trajet sont préparées en ligne au départ, pour marcher aussi sous terre ; seul leur texte part, sans votre position ni votre compte. Sans réseau, la voix de l'iPhone prend le relais.")
                }
            }
            .onAppear { model.voice.refresh() }

            Section {
                LabeledContent("Autorisation", value: locationStatus)
                if model.location.isDenied || model.location.authorization == .notDetermined {
                    Button(model.location.isDenied ? String(localized: "Ouvrir les réglages iOS") : String(localized: "Autoriser la localisation")) {
                        if model.location.isDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        } else {
                            model.location.requestAccess()
                        }
                    }
                }
                if model.location.authorization == .authorizedWhenInUse {
                    Button("Autoriser « Toujours »") {
                        model.location.requestAlwaysAccess()
                        // iOS ne repose pas la question : sinon, c'est dans Réglages iOS.
                        Task {
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            if !model.location.isAlwaysAuthorized, let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        }
                    }
                }
            } header: {
                Text("Localisation et arrière-plan")
            } footer: {
                Text(model.location.isAlwaysAuthorized
                     ? String(localized: "Le guidage continue écran verrouillé ou dans une autre app : GPS, capteurs, temps réel, annonces et écran verrouillé. Si iOS ferme l'app en route, le trajet reprend dès que vous la rouvrez. Fermée en la balayant, elle s'arrête vraiment : plus de GPS ni de flèche bleue.")
                     : String(localized: "Le guidage continue écran verrouillé ou dans une autre app (flèche bleue en haut de l'écran). Si iOS ferme l'app en route, le trajet reprend dès que vous la rouvrez. Fermée en la balayant, elle s'arrête vraiment : plus de GPS ni de flèche bleue."))
            }

            Section {
                Toggle("Itinéraires sans escaliers", isOn: Binding(get: { model.wheelchair }, set: { model.wheelchair = $0 }))
            } header: {
                Text("Accessibilité")
            } footer: {
                Text("Fauteuil roulant, poussette, valise : seuls les itinéraires accessibles sont proposés, y compris quand le trajet est recalculé en route. Les itinéraires indiquent aussi l'entrée et la sortie de gare à prendre, et où monter dans la rame pour sortir au plus près. L'état des ascenseurs en temps réel n'est pas encore pris en compte : vérifiez-le sur place en cas de doute.")
            }

            Section {
                Button {
                    showSafety = true
                } label: {
                    Label("Alerte 3117 et SMS au 31177", systemImage: "shield")
                }
            } header: {
                Text("Sécurité")
            } footer: {
                Text("Victime ou témoin d'une agression, d'un harcèlement ou d'une situation dangereuse : le 3117 (appel gratuit, 24 h/24) et le SMS au 31177 fonctionnent sur tout le réseau francilien. Pendant un trajet guidé, le bouton bouclier prépare le SMS avec la ligne, le train et les arrêts. En cas d'urgence vitale : 17, 15, 18 ou 112.")
            }

            if model.crowdClient != nil {
                Section {
                    Toggle("Partager la position de ma rame", isOn: $crowdSharing)
                        .onChange(of: crowdSharing) { _, _ in UserDefaults.standard.set(true, forKey: CrowdSharing.askedKey) }
                } header: {
                    Text("Aider les autres voyageurs")
                } footer: {
                    Text("Activé par défaut. Pendant un trajet guidé, quand le GPS capte (bus, tram, RER ou train en surface), Mon Réseau IDF envoie la position de votre véhicule avec sa ligne et sa direction, sans votre compte ni identifiant de l'iPhone : un numéro tiré au hasard pour chaque section du trajet. Le serveur s'en sert quelques minutes pour placer le véhicule à sa vraie position sur la carte et corriger les horaires de ceux qui l'attendent, puis l'oublie. Rien n'est envoyé hors d'un trajet guidé, ni sous terre.")
                }
            }

            if model.config.accountHost != nil {
                Section {
                    Toggle("Statistiques d'utilisation", isOn: $statsEnabled)
                        .onChange(of: statsEnabled) { _, enabled in Statistiques.setEnabled(enabled) }
                } footer: {
                    Text("Pour savoir combien de personnes utilisent l'app et ce qui leur sert : première ouverture, durée d'utilisation, écrans et fonctions utilisés, rattachés à un numéro tiré au hasard, jamais à votre compte. Ni position, ni recherche. Désactivées, tout ce qui vient de votre iPhone est effacé.")
                }
            }

            // Outil de test : le tableau de bord des statistiques (version TestFlight seulement).
            #if OUTILS || DEBUG
            Section {
                NavigationLink {
                    StatistiquesView()
                } label: {
                    Label("Statistiques de l'app", systemImage: "chart.xyaxis.line")
                }
                .accessibilityIdentifier("diagnostics.stats.dashboard")
                NavigationLink {
                    RecordingsListView()
                } label: {
                    Label("Enregistrements de trajets", systemImage: "record.circle")
                }
                .accessibilityIdentifier("diagnostics.recordings.list")
            } header: {
                Text("Outils de test")
            } footer: {
                Text("Statistiques : combien de personnes utilisent l'app, combien de temps, ce qu'elles consultent. Enregistrements : les trajets enregistrés pendant le guidage (bouton rouge), pour régler la localisation. Absents de la version App Store.")
            }
            #endif

            Section {
                Picker("Effets et animations", selection: Binding(get: { Effects.shared.mode }, set: { Effects.shared.mode = $0 })) {
                    ForEach(Effects.Mode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                if Effects.shared.mode == .automatic {
                    LabeledContent("En ce moment", value: Effects.shared.reduced ? String(localized: "réduits (Économie d'énergie)") : String(localized: "complets"))
                }
            } header: {
                Text("Économie d'énergie")
            } footer: {
                Text("Réduits, l'app garde toutes ses fonctions, sans les animations décoratives (reflets, pulsations, confettis, traits de vitesse), et la carte du guidage se redessine un peu moins souvent. « Automatique » les réduit quand le mode Économie d'énergie de l'iPhone est activé. Dans tous les cas, le GPS se met en veille dans les tunnels du métro et la boussole ne sert qu'à pied.")
            }

            Section {
                Toggle("Vibrations", isOn: $haptics)
                    .onChange(of: haptics) { _, on in if on { Haptic.confirm.play() } }
            } footer: {
                Text("Légères quand vous choisissez ou triez, plus marquées quand vous validez ou changez d'étape, fortes juste avant l'arrêt où descendre.")
            }

            Section {
                // Outil de debug : le journal du trajet n'existe que dans la version de test (TestFlight).
                #if OUTILS || DEBUG
                if TripJournal.exists {
                    ShareLink(item: TripJournal.url) {
                        Label("Envoyer le journal du dernier trajet", systemImage: "doc.text.magnifyingglass")
                    }
                    .accessibilityIdentifier("diagnostics.journal.share")
                } else {
                    Text("Aucun trajet enregistré pour l'instant.")
                        .foregroundStyle(Theme.muted)
                }
                #endif
                LabeledContent("Dernière validation Navigo reçue", value: NavigoValidations.last.map { LigneFormat.time($0) } ?? "aucune")
            } header: {
                Text("Suivi sous terre")
            } footer: {
                #if OUTILS || DEBUG
                Text("Pendant le guidage, Mon Réseau IDF note sur votre iPhone les positions données par iOS (GPS, Wi-Fi, antennes), les capteurs et ses décisions. Rien n'est envoyé : si un trajet se passe mal, partagez ce journal pour qu'on corrige la détection sur un vrai trajet.\n\nPasse Navigo dans le Wallet de l'iPhone : Mon Réseau IDF peut savoir quand vous validez au portique. Dans l'app Raccourcis › Automatisation › + › Transaction, choisissez votre carte Navigo, « Exécuter immédiatement », puis l'action « Validation au portique Navigo » de Mon Réseau IDF. iOS ne la déclenche pas toujours en mode Express : la ligne ci-dessus montre si elle arrive.")
                #else
                Text("Passe Navigo dans le Wallet de l'iPhone : Mon Réseau IDF peut savoir quand vous validez au portique. Dans l'app Raccourcis › Automatisation › + › Transaction, choisissez votre carte Navigo, « Exécuter immédiatement », puis l'action « Validation au portique Navigo » de Mon Réseau IDF. iOS ne la déclenche pas toujours en mode Express : la ligne ci-dessus montre si elle arrive.")
                #endif
            }

            Section {
                HStack(spacing: 14) {
                    AppMark(size: 52)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(AppInfo.name)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(Theme.text)
                        Text("Développée par \(AppInfo.developer)")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                        Text(AppInfo.versionLabel)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.faint)
                            .monospacedDigit()
                    }
                }
                .padding(.vertical, 4)
                Button("Revoir la présentation") { welcomeSeen = false }
                if WhatsNewView.isPending(welcomeSeen: true, seenVersion: "") {
                    Button("Nouveautés de la version \(WhatsNewView.version)") { whatsNewSeen = "" }
                }
                LabeledContent("Position utilisée", value: model.location.isGuiding ? String(localized: "oui, trajet guidé en cours") : String(localized: "non"))
                if model.guidance != nil {
                    Button("Arrêter le trajet en cours", role: .destructive) { model.stopGuidance(undoable: true) }
                }
                Text("Données : Île-de-France Mobilités, via la plateforme PRIM (API Navitia).")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
                Link("prim.iledefrance-mobilites.fr", destination: URL(string: "https://prim.iledefrance-mobilites.fr")!)
                NavigationLink("Licences") { LicensesView() }
            } header: {
                Text("À propos")
            } footer: {
                Text("\(AppInfo.name) est une application indépendante : elle n'est ni éditée ni approuvée par Île-de-France Mobilités, la RATP ou la SNCF.\n\nHors trajet guidé, l'app lit votre position une seule fois à l'ouverture. Pendant un trajet guidé, la flèche bleue d'iOS en haut de l'écran montre que le suivi continue écran verrouillé : elle disparaît à l'arrivée, quand vous arrêtez le trajet, ou si vous le retirez de l'écran verrouillé.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .sheet(isPresented: $showSafety) {
            SafetySheet(message: SafetyAlert.message(leg: nil, nextStop: nil))
                .statistiques("alerte_securite")
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showProfile) {
            ProfileView()
                .statistiques("profil")
                .presentationDragIndicator(.visible)
        }
        .navigationTitle("Réglages")
        .toolbarBackground(Theme.background, for: .navigationBar)
    }

    private var locationStatus: String {
        switch model.location.authorization {
        case .authorizedAlways: return String(localized: "Toujours")
        case .authorizedWhenInUse: return String(localized: "Pendant l'utilisation")
        case .denied: return String(localized: "Refusée")
        case .restricted: return String(localized: "Restreinte")
        case .notDetermined: return String(localized: "Pas encore demandée")
        @unknown default: return String(localized: "Inconnue")
        }
    }
}
