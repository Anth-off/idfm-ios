import SwiftUI
import WidgetKit

@main
struct DBLWidgetsBundle: WidgetBundle {
    var body: some Widget {
        ShiftLiveActivity()
        if #available(iOS 18.0, *) {
            ProductionControl()
            ToiletControl()
            PauseControl()
            ConveyorControl()
            TrashControl()
        }
    }
}

/// Les boutons tournent dans l'app (LiveActivityIntent) : rien à faire dans l'extension.
enum QuickCommandRunner {
    static func run(_ command: QuickCommand) async {}
}
