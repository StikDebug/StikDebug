import ActivityKit
import Foundation

struct KeepAliveActivityAttributes: ActivityAttributes {
    enum Work: String, Codable, Hashable {
        case pairing, pairingSetup, pairingDevice, pairingConfirmation, appleTVCode, paired
        case jit, script, stoppingScript, finishingJIT, jitComplete, scriptFinished, scriptFailed, scriptStopped
        case location, route

        var title: String {
            switch self {
            case .pairing: return String(localized: "StikDebug pairing code")
            case .pairingSetup, .pairingDevice, .pairingConfirmation, .appleTVCode:
                return String(localized: "Pairing device")
            case .paired: return String(localized: "Successfully paired")
            case .jit: return String(localized: "Enabling JIT")
            case .script: return String(localized: "Running Script")
            case .stoppingScript: return String(localized: "Stopping Script")
            case .finishingJIT: return String(localized: "Finishing JIT")
            case .jitComplete: return String(localized: "JIT request complete")
            case .scriptFinished: return String(localized: "Script finished")
            case .scriptFailed: return String(localized: "Script failed")
            case .scriptStopped: return String(localized: "Script stopped")
            case .location: return String(localized: "Simulating location")
            case .route: return String(localized: "Simulating route")
            }
        }

        var systemImage: String {
            switch self {
            case .pairing, .pairingSetup, .pairingDevice, .pairingConfirmation, .appleTVCode: return "link"
            case .paired, .jitComplete, .scriptFinished: return "checkmark.circle.fill"
            case .scriptFailed: return "exclamationmark.circle.fill"
            case .jit, .finishingJIT: return "bolt.fill"
            case .script, .stoppingScript: return "terminal.fill"
            case .scriptStopped: return "stop.circle.fill"
            case .location: return "location.fill"
            case .route: return "point.topleft.down.curvedto.point.bottomright.up"
            }
        }

        var detail: String? {
            switch self {
            case .pairingSetup:
                return String(localized: "In Settings, go to Privacy & Security → Developer Mode.")
            case .pairingConfirmation:
                return String(localized: "Follow the prompts in Settings. Enter your device passcode there if asked.")
            case .appleTVCode:
                return String(localized: "Enter the code shown on your Apple TV in StikDebug.")
            case .paired, .scriptFailed, .scriptStopped:
                return String(localized: "Return to StikDebug.")
            case .jitComplete, .scriptFinished:
                return String(localized: "You can now use the app.")
            default:
                return nil
            }
        }

        var isComplete: Bool {
            switch self {
            case .paired, .jitComplete, .scriptFinished, .scriptFailed, .scriptStopped: return true
            default: return false
            }
        }

        var isDebugging: Bool {
            switch self {
            case .jit, .script, .stoppingScript, .finishingJIT, .jitComplete, .scriptFinished, .scriptFailed, .scriptStopped:
                return true
            default:
                return false
            }
        }
    }

    struct ContentState: Codable, Hashable {
        let work: Work
        let code: String?
        var detail: String? = nil
        var destination: String? = nil
        var isPaused: Bool? = nil
    }
}
