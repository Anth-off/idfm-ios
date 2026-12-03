import AppIntents
import SwiftUI
import WidgetKit

/// Bouton du Centre de contrôle, de l'écran verrouillé et du bouton Action : démarre ou arrête l'enregistrement.
struct RecordControl: ControlWidget {
    static let kind = "com.anthoff.temoin.control.enregistrer"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: ToggleRecordingIntent()) {
                Label("Témoin", systemImage: "mic.circle.fill")
            }
        }
        .displayName("Enregistrer (Témoin)")
        .description("Démarre l'enregistrement, ou l'arrête s'il est en cours. Marche iPhone verrouillé.")
    }
}
