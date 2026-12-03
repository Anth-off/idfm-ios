import SwiftUI
import VoiceCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var locationProvider = LocationProvider()

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Picker("Sensibilité", selection: $model.preferences.sensitivity) {
                    ForEach(Sensitivity.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(model.preferences.sensitivity.explanation)
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                Picker("Marges autour des voix", selection: $model.preferences.margins) {
                    ForEach(MarginLength.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Détection des voix")
            } footer: {
                Text("Les marges gardent un peu de son avant et après chaque voix, pour ne couper aucun mot. Ces réglages s'appliquent aux prochains enregistrements ; un enregistrement déjà fait peut être redécoupé depuis sa fiche.")
            }

            Section {
                Picker("Nettoyage", selection: $model.preferences.cleaning) {
                    ForEach(CleaningLevel.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(model.preferences.cleaning.explanation)
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                Toggle("Bip entre deux passages", isOn: $model.preferences.markers)
            } header: {
                Text("Fichier des voix")
            } footer: {
                Text("Le bip montre à l'écoute qu'un moment sans voix a été retiré. L'original, lui, n'est jamais nettoyé ni coupé.")
            }

            Section {
                Picker("Qualité", selection: $model.preferences.quality) {
                    ForEach(RecordingQuality.allCases) { quality in
                        Text("\(quality.label) (\(quality.sizePerHour))").tag(quality)
                    }
                }
                Picker("Micro", selection: $model.preferences.microphone) {
                    ForEach(MicrophoneChoice.allCases) { Text($0.label).tag($0) }
                }
                Text(model.preferences.microphone.explanation)
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                Toggle("Vibrer au début et à la fin", isOn: $model.preferences.vibrate)
                Toggle("Écran noir au démarrage", isOn: $model.preferences.discreetOnStart)
            } header: {
                Text("Enregistrement")
            } footer: {
                Text("Une vibration au démarrage, deux à l'arrêt : utile iPhone dans la poche. L'écran noir cache l'enregistrement quand vous gardez l'iPhone en main.")
            }

            Section {
                Toggle("Horodatage certifié", isOn: $model.preferences.timestamping)
                Toggle("Noter le lieu", isOn: Binding(
                    get: { model.preferences.location },
                    set: { enabled in
                        model.preferences.location = enabled
                        if enabled {
                            Task { await locationProvider.requestAuthorization() }
                        }
                    }
                ))
            } header: {
                Text("Preuves")
            } footer: {
                Text("Horodatage : à l'arrêt, l'empreinte de l'original (jamais le son) est signée par un organisme indépendant (Sectigo, DigiCert ou FreeTSA), ce qui prouve que le fichier existait à cette heure et n'a pas été modifié. Lieu : la position au début de l'enregistrement figure dans le rapport.")
            }

            Section {
                Toggle("Verrouiller avec Face ID", isOn: $model.preferences.faceIDLock)
            } header: {
                Text("Confidentialité")
            } footer: {
                Text("Face ID ou le code de l'iPhone sont demandés pour ouvrir l'app. L'enregistrement depuis le Centre de contrôle, l'écran verrouillé, le bouton Action ou Siri marche toujours.")
            }

            Section {
                NavigationLink {
                    QuickStartGuideView()
                } label: {
                    Label("Démarrer sans ouvrir l'app", systemImage: "bolt.circle")
                }
                NavigationLink {
                    LegalInfoView()
                } label: {
                    Label("Ce que dit la loi", systemImage: "building.columns")
                }
            } header: {
                Text("Aide")
            }

            Section {
                LabeledContent("Enregistrements", value: "\(model.sessions.count)")
                LabeledContent("Place utilisée", value: TemoinFormat.size(model.storageUsed))
                LabeledContent("Place libre", value: TemoinFormat.size(model.storageFree))
                LabeledContent("Version", value: DeviceInfo.appVersion)
            } header: {
                Text("Sur cet iPhone")
            } footer: {
                Text("Les enregistrements restent sur l'iPhone (et dans sa sauvegarde iCloud si elle est activée). Ils sont aussi dans l'app Fichiers › Sur mon iPhone › Témoin.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("Réglages")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("OK") { dismiss() }
            }
        }
        .onAppear { model.refreshStorage() }
    }
}
