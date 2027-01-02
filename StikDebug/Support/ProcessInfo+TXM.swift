//
//  ProcessInfo+TXM.swift
//  StikDebug
//

import Foundation
import StikCore

public extension ProcessInfo {
    var hasTXM: Bool {
        isTXMOverridden || supportsTXM
    }

    var isTXMOverridden: Bool {
        UserDefaults.standard.bool(forKey: UserDefaults.Keys.txmOverride)
    }
}
