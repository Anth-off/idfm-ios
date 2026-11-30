import AppIntents
import SwiftUI
import WidgetKit

// Commandes du centre de contrôle et du bouton Action (iOS 18).

@available(iOS 18.0, *)
struct ToiletControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.anthoff.dbltrack.control.toilettes") {
            ControlWidgetButton(action: ToggleToiletIntent()) {
                Label("Toilettes", systemImage: "toilet.fill")
            }
        }
        .displayName("Toilettes")
        .description("Début ou fin d'une pause toilettes dans DBLTrack.")
    }
}

@available(iOS 18.0, *)
struct PauseControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.anthoff.dbltrack.control.pause") {
            ControlWidgetButton(action: TogglePauseIntent()) {
                Label("Pause", systemImage: "cup.and.saucer.fill")
            }
        }
        .displayName("Pause")
        .description("Début ou fin d'une pause dans DBLTrack.")
    }
}

@available(iOS 18.0, *)
struct ConveyorControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.anthoff.dbltrack.control.convoyeur") {
            ControlWidgetButton(action: LogConveyorIntent()) {
                Label("Convoyeur", systemImage: "hand.raised.fill")
            }
        }
        .displayName("Déblocage convoyeur")
        .description("Note un déblocage de convoyeur dans DBLTrack.")
    }
}
