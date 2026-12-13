import Foundation

enum KeepAliveMethod: String {
    case silentAudio, backgroundLocation, liveActivities

    static var defaultMethod: Self {
        KeepAliveLiveActivity.isAvailable ? .liveActivities : .silentAudio
    }

    static var current: Self {
        UserDefaults.standard.string(forKey: UserDefaults.Keys.keepAliveMethod)
            .flatMap(Self.init(rawValue:)) ?? defaultMethod
    }

    static func migrateSelection() {
        let defaults = UserDefaults.standard
        if let stored = defaults.string(forKey: UserDefaults.Keys.keepAliveMethod),
           let method = Self(rawValue: stored) {
            if method == .liveActivities, !KeepAliveLiveActivity.isAvailable {
                defaults.set(Self.silentAudio.rawValue, forKey: UserDefaults.Keys.keepAliveMethod)
            }
            return
        }

        if defaults.object(forKey: "keepAliveAudio") == nil,
           defaults.object(forKey: "keepAliveLocation") == nil,
           defaults.object(forKey: "keepAliveLiveActivities") == nil {
            defaults.set(defaultMethod.rawValue, forKey: UserDefaults.Keys.keepAliveMethod)
            return
        }

        let audioWasEnabled = defaults.object(forKey: "keepAliveAudio") as? Bool ?? true
        let locationWasEnabled = defaults.object(forKey: "keepAliveLocation") as? Bool ?? true
        let method: Self
        if !audioWasEnabled, locationWasEnabled {
            method = .backgroundLocation
        } else if !audioWasEnabled,
                  defaults.bool(forKey: "keepAliveLiveActivities"),
                  KeepAliveLiveActivity.isAvailable {
            method = .liveActivities
        } else {
            method = .silentAudio
        }
        defaults.set(method.rawValue, forKey: UserDefaults.Keys.keepAliveMethod)
    }

    static func select(_ method: Self) {
        let previous = current
        guard method != previous, method != .liveActivities || KeepAliveLiveActivity.isAvailable else { return }
        UserDefaults.standard.set(method.rawValue, forKey: UserDefaults.Keys.keepAliveMethod)

        switch previous {
        case .silentAudio: BackgroundAudioManager.shared.configurationDidChange()
        case .backgroundLocation: BackgroundLocationManager.shared.configurationDidChange()
        case .liveActivities:
            KeepAliveLiveActivity.endActiveSessions()
            if method != .silentAudio {
                BackgroundAudioManager.shared.configurationDidChange()
            }
        }

        switch method {
        case .silentAudio:
            BackgroundAudioManager.shared.configurationDidChange()
        case .backgroundLocation:
            BackgroundLocationManager.shared.requestAuthorizationIfNeeded()
            BackgroundLocationManager.shared.configurationDidChange()
        case .liveActivities:
            BackgroundAudioManager.shared.configurationDidChange()
        }
    }
}
