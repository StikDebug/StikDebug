import AppIntents
import Foundation

enum KeepAliveControl: String, AppEnum {
    case pause, resume, clear, detach

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Live Activity Action"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .pause: "Pause Simulation",
        .resume: "Resume Simulation",
        .clear: "Stop Simulation",
        .detach: "Stop and Detach"
    ]
}

struct KeepAliveControlIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Control StikDebug Live Activity"
    static let openAppWhenRun = false
    static let isDiscoverable = false

    @Parameter(title: "Activity") var activityID: String
    @Parameter(title: "Action") var control: KeepAliveControl

    init() {}

    init(_ control: KeepAliveControl, activityID: String) {
        self.control = control
        self.activityID = activityID
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !KEEP_ALIVE_WIDGET
        switch control {
        case .pause, .resume:
            LocationSimulationSession.shared.setPaused(control == .pause, activityID: activityID)
        case .clear:
            try await LocationSimulationSession.shared.clear(activityID: activityID)
        case .detach:
            DebugKeepAliveLease.stopScript(activityID: activityID)
        }
        #endif
        return .result()
    }
}
