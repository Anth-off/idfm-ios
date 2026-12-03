import SwiftUI
import WidgetKit

@main
struct TemoinWidgetsBundle: WidgetBundle {
    var body: some Widget {
        RecordingLiveActivity()
        RecordControl()
    }
}

/// Les intentions tournent dans l'app (AudioRecordingIntent, LiveActivityIntent) : rien à faire ici.
enum RecordingCommandRunner {
    static func run(_ command: RecordingCommand) async {}
}
