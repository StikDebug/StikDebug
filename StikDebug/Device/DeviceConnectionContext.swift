//
//  DeviceConnectionContext.swift
//  StikDebug
//
//  Created by Stephen.
//

import Foundation

enum DeviceConnectionContext {
    static let defaultTargetIPAddress = "10.7.0.1"

    struct Configuration: Equatable {
        let targetIPAddress: String
        let portOverride: String
        let pairingFileURL: URL
        private let fileNumber: UInt64?
        private let modificationDate: Date?
        private let fileSize: UInt64?

        init() {
            targetIPAddress = DeviceConnectionContext.targetIPAddress
            portOverride = UserDefaults.standard.string(forKey: UserDefaults.Keys.remotePairingPort)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let url = PairingFileStore.prepareURL()
            pairingFileURL = url
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            fileNumber = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
            modificationDate = attributes?[.modificationDate] as? Date
            fileSize = (attributes?[.size] as? NSNumber)?.uint64Value
        }
    }

    static var targetIPAddress: String {
        let stored = UserDefaults.standard
            .string(forKey: UserDefaults.Keys.targetDeviceIP)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let stored, !stored.isEmpty else {
            return defaultTargetIPAddress
        }
        return stored
    }

    static func recordSuccessfulLoopbackConnection(to targetIP: String) {
        let key = UserDefaults.Keys.hasConnectedThroughLoopbackVPN
        guard targetIP == defaultTargetIPAddress, !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
    }
}
