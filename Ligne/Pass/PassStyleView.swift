import LigneCore
import SwiftUI
import UIKit

struct PassStyleView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(PassColor.key) private var color = PassColor.blue

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            palette
            VStack(alignment: .leading, spacing: 6) {
                Toggle(isOn: Binding(
                    get: { model.networkPass.funEnabled },
                    set: { model.networkPass.chooseLanguage($0 ? L10n.funIdentifier : "fr") }
                )) {
                    Label("Français fun", systemImage: "face.smiling").font(.headline)
                }
                .tint(color.ink)
                .accessibilityIdentifier("networkpass.fun")
                if model.networkPass.needsLanguageRestart {
                    Text("Pour changer de langue, fermez l'app (balayez-la vers le haut dans le sélecteur d'apps), puis rouvrez-la.")
                        .font(.footnote).foregroundStyle(Theme.warningText)
                } else {
                    Text("Tutoiement, vannes et annonces vocales qui chambrent.")
                        .font(.footnote).foregroundStyle(Theme.textSecondary)
                }
            }.card()
            PassIconPicker()
        }
    }

    private var palette: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Couleur des onglets et du Pass").font(.subheadline.bold())
            HStack(spacing: 12) {
                ForEach(PassColor.allCases, id: \.self) { item in
                    Button { color = item } label: {
                        Circle().fill(item.accent).frame(width: 34, height: 34)
                            .overlay {
                                if item == color { Image(systemName: "checkmark").bold().foregroundStyle(Theme.background) }
                            }
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(item.name))
                    .accessibilityAddTraits(item == color ? .isSelected : [])
                    .accessibilityIdentifier("networkpass.color." + item.rawValue)
                }
            }
        }
    }

}
