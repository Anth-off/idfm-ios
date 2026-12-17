import SwiftUI
import UIKit

struct PassIcon: Identifiable {
    let motif: String
    let color: String
    let title: String
    var id: String { "Pass" + motif + color }

    static var collection: [PassIcon] {
        let motifs = [("Mascot", String(localized: "Mascotte")), ("Train", String(localized: "Rame")),
                      ("Ticket", String(localized: "Ticket")), ("Bus", String(localized: "Bus")),
                      ("Metro", String(localized: "Métro"))]
        let colors = [("Blue", String(localized: "Bleu électrique")), ("Mint", String(localized: "Menthe")),
                      ("Purple", String(localized: "Violet")), ("Coral", String(localized: "Corail")),
                      ("Sun", String(localized: "Soleil")), ("Pink", String(localized: "Rose"))]
        return colors.flatMap { tone in
            motifs.map { design in
                PassIcon(motif: design.0, color: tone.0, title: design.1 + " · " + tone.1)
            }
        }
    }
}

struct PassIconPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var active: String?
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        let unlocked = model.networkPass.unlocked
        VStack(alignment: .leading, spacing: 12) {
            if unlocked {
                Label("Icône de l’app", systemImage: "app.dashed").font(.headline)
                    .accessibilityAddTraits(.isHeader)
                let icons = PassIcon.collection
                let selected = icons.first { $0.id == active }
                Text(selected?.title ?? String(localized: "Icône d’origine"))
                    .font(.footnote.weight(.medium)).foregroundStyle(Theme.textSecondary)
                // Une rangée par couleur, dans le même ordre de motifs pour faciliter la comparaison.
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 32), spacing: 8), count: 5), spacing: 10) {
                    ForEach(icons) { icon in
                        Button { change(to: icon.id) } label: {
                            Image(icon.id + "Preview")
                                .resizable().scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                                .overlay(alignment: .bottomTrailing) {
                                    if icon.id == active {
                                        Image(systemName: "checkmark.circle.fill")
                                            .symbolRenderingMode(.palette).foregroundStyle(.white, Color(hex: "0739AA"))
                                            .font(.headline).background(.white, in: Circle()).offset(x: 2, y: 2)
                                    }
                                }
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(icon.title)
                        .accessibilityIdentifier("networkpass.icon." + icon.id)
                        .accessibilityAddTraits(icon.id == active ? .isSelected : [])
                    }
                }
                .disabled(busy || !UIApplication.shared.supportsAlternateIcons)
                if !UIApplication.shared.supportsAlternateIcons {
                    Text("Le changement d’icône est indisponible sur cet appareil.")
                        .font(.footnote).foregroundStyle(Theme.textSecondary)
                }
            }
            if active != nil {
                Button("Revenir à l’icône d’origine") { change(to: nil) }
                    .frame(minHeight: 44).disabled(busy)
            }
            if failed {
                Text("Impossible de changer l’icône. Réessayez dans un instant.")
                    .foregroundStyle(Theme.warningText).font(.footnote)
            }
        }
        .onChange(of: phase, initial: true) { _, value in
            if value == .active { active = UIApplication.shared.alternateIconName }
        }
    }

    private func change(to name: String?) {
        guard !busy, active != name, phase == .active, name == nil || model.networkPass.unlocked else { return }
        busy = true
        failed = false
        Task { @MainActor in
            defer { busy = false }
            do {
                try await UIApplication.shared.setAlternateIconName(name)
                active = UIApplication.shared.alternateIconName
            } catch {
                failed = true
            }
        }
    }
}
