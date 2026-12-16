import Darwin
import Foundation
import Network

struct ConnectionDiagnosis: Equatable {
    enum Problem {
        case pairingFile, invalidAddress, pairingRejected, deviceLocked, developerMode
        case developerService, cellular, networkUnavailable, noVPN, vpnUnresponsive, loopbackInterrupted, serviceUnreachable, connectionRefused, unknown
    }

    let problem: Problem
    let isLocal: Bool

    var title: String {
        switch problem {
        case .pairingFile: return String(localized: "Pairing file unavailable")
        case .invalidAddress: return String(localized: "Invalid target address")
        case .pairingRejected: return String(localized: "Pairing file rejected")
        case .deviceLocked: return String(localized: "Device is locked")
        case .developerMode: return String(localized: "Developer Mode is off")
        case .developerService: return String(localized: "Developer service unavailable")
        case .cellular: return String(localized: "Enable Airplane Mode")
        case .networkUnavailable: return String(localized: "Disable Airplane Mode")
        case .noVPN: return String(localized: "Start the Loopback VPN")
        case .vpnUnresponsive: return String(localized: "Loopback VPN is unavailable")
        case .loopbackInterrupted: return String(localized: "Loopback connection interrupted")
        case .serviceUnreachable: return String(localized: "Device isn’t reachable")
        case .connectionRefused: return String(localized: "Connection refused")
        case .unknown: return String(localized: "Couldn’t connect to the device")
        }
    }

    var systemImage: String {
        switch problem {
        case .pairingFile, .pairingRejected: return "doc.badge.plus"
        case .invalidAddress: return "network"
        case .deviceLocked: return "lock.fill"
        case .developerMode: return "hammer.fill"
        case .developerService: return "externaldrive.badge.exclamationmark"
        case .cellular, .networkUnavailable: return "airplane"
        case .noVPN, .vpnUnresponsive: return "shield.slash"
        case .loopbackInterrupted, .serviceUnreachable, .connectionRefused: return "antenna.radiowaves.left.and.right.slash"
        case .unknown: return "exclamationmark.triangle"
        }
    }

    var hasSimpleError: Bool { problem != .unknown }

    var canConnectVPN: Bool { isLocal && (problem == .noVPN || problem == .vpnUnresponsive) }

    var detectedSummary: String? {
        switch problem {
        case .cellular: return "Cellular"
        case .networkUnavailable: return "No Wi-Fi or cellular connection"
        case .noVPN: return "Loopback VPN disconnected"
        case .unknown: return nil
        default: return title
        }
    }

    var message: String {
        switch problem {
        case .pairingFile, .pairingRejected:
            if #available(iOS 27.0, *) {
                return String(localized: "Generate and place a new pairing file using Settings → Pair a Device.")
            }
            return String(localized: "Generate and place a new pairing file using iloader.")
        case .invalidAddress:
            return String(localized: "Check Target Device IP in Settings. Enter an IPv4 address such as 10.7.0.1.")
        case .deviceLocked:
            return String(localized: "Unlock the target device and try again.")
        case .developerMode:
            return String(localized: "Enable Developer Mode in the target device’s Settings → Privacy & Security, then follow its restart instructions.")
        case .developerService:
            return String(localized: "Check that Developer Mode is enabled. Try reconnecting; if the service is still unavailable, redownload the developer disk image in Settings.")
        case .cellular:
            return String(localized: "Keep the Loopback VPN connected. Enable Airplane Mode by swiping down from the top-right corner of your screen and tapping the airplane icon, then return here.")
        case .networkUnavailable:
            return String(localized: "Disable Airplane Mode by swiping down from the top-right corner of your screen and tapping the airplane icon, then return here.")
        case .noVPN:
            return String(localized: "Turn on your loopback VPN, then return here.")
        case .vpnUnresponsive:
            return String(localized: "Check that your loopback VPN is running, then return here.")
        case .loopbackInterrupted:
            return String(localized: "Check that your loopback VPN is still connected.")
        case .serviceUnreachable:
            return isLocal
                ? String(localized: "The device’s pairing service isn’t reachable. Check Remote Pairing Port in Settings. If it still fails, restart the device and start your loopback VPN again.")
                : String(localized: "Check Target Device IP and Remote Pairing Port in Settings, and make sure the target device is reachable on your network.")
        case .connectionRefused:
            return String(localized: "Restart the target device, then try again.")
        case .unknown:
            return String(localized: "Unlock the target device and try again. If the error continues, restart the target device.")
        }
    }
}

enum ConnectionDiagnostics {
    struct NetworkConditions {
        let wifi: Bool
        let cellular: Bool
    }

    enum Stage: String {
        case pairingFile, targetAddress, tunnel
    }

    static func annotate(_ error: NSError, stage: Stage, targetIP: String, port: UInt16? = nil) -> NSError {
        var info = error.userInfo
        info["ConnectionStage"] = stage.rawValue
        info["ConnectionTargetIP"] = targetIP
        if let port { info["ConnectionPort"] = Int(port) }
        return NSError(domain: error.domain, code: error.code, userInfo: info)
    }

    static func diagnose(_ error: NSError, targetIP: String) -> ConnectionDiagnosis {
        let target = error.userInfo["ConnectionTargetIP"] as? String ?? targetIP
        let isLocal = target == DeviceConnectionContext.defaultTargetIPAddress
        if let problem = knownProblem(error) {
            return ConnectionDiagnosis(problem: problem, isLocal: isLocal)
        }
        let port = (error.userInfo["ConnectionPort"] as? Int).flatMap(UInt16.init(exactly:))
        let conditions = isLocal ? networkConditions() : nil
        let usesCellular = conditions.map { $0.cellular && !$0.wifi } ?? false
        let reachable = port.map { testService(targetIP: target, port: $0) }
        let hasVPN = isLocal ? hasActiveTunnel() : nil
        let loopback = hasVPN == true && reachable != true ? testLoopback(targetIP: target) : nil
        let diagnosis = assessment(isLocal: isLocal, cellular: usesCellular, hasVPN: hasVPN, loopback: loopback, reachable: reachable, networkUnavailable: conditions.map { !$0.wifi && !$0.cellular } ?? false)
        if isLocal, diagnosis.problem == .unknown, isDeviceSocketFailure(error) {
            return ConnectionDiagnosis(problem: .loopbackInterrupted, isLocal: true)
        }
        return diagnosis
    }

    static func knownProblem(_ error: NSError) -> ConnectionDiagnosis.Problem? {
        let stage = error.userInfo["ConnectionStage"] as? String
        let detail = error.localizedDescription.lowercased()
        if detail.contains("plist") && detail.contains("missing field") && detail.contains("public_key") {
            return .pairingRejected
        }
        if stage == Stage.pairingFile.rawValue { return .pairingFile }
        if stage == Stage.targetAddress.rawValue { return .invalidAddress }
        if stage == Stage.tunnel.rawValue && detail.contains("socket(os") &&
            detail.contains("code: 54,") && detail.contains("connection reset by peer") {
            return .pairingRejected
        }
        if detail.contains("invalidhostid") || detail.contains("invalid host id") || detail.contains("pairverifyfailed") { return .pairingRejected }
        if detail.contains("devicelocked") || detail.contains("device locked") || detail.contains("passwordprotected") { return .deviceLocked }
        if detail.contains("developermodenotenabled") || detail.contains("developer mode is not enabled") { return .developerMode }
        if detail.contains("servicenotfound") || detail.contains("service not found") || detail.contains("imagenotmounted") || detail.contains("image not mounted") { return .developerService }
        if (error.domain == NSPOSIXErrorDomain && error.code == Int(ECONNREFUSED)) ||
            (detail.contains("connection refused") && (detail.contains("(os error 61)") || detail.contains("code: 61,"))) {
            return .connectionRefused
        }
        return nil
    }

    static func loopbackRetryDelay(for error: NSError, targetIP: String, retries: Int) -> TimeInterval? {
        guard targetIP == DeviceConnectionContext.defaultTargetIPAddress,
              error.userInfo["ConnectionStage"] as? String == Stage.tunnel.rawValue else { return nil }
        if retries == 1, isDeviceSocketFailure(error) { return 1.5 }
        if retries == 2, isDeviceSocketFailure(error) { return 3 }
        guard retries == 0 else { return nil }
        let problem = knownProblem(error)
        if problem == nil || problem == .connectionRefused ||
            error.localizedDescription.localizedCaseInsensitiveContains("connection reset by peer") {
            return 0.6
        }
        return nil
    }

    private static func isDeviceSocketFailure(_ error: NSError) -> Bool {
        error.userInfo["ConnectionStage"] as? String == Stage.tunnel.rawValue &&
            error.localizedDescription.localizedCaseInsensitiveContains("connect: device socket io failed")
    }

    static func assessment(isLocal: Bool, cellular: Bool, hasVPN: Bool?, loopback: Bool?, reachable: Bool?, networkUnavailable: Bool = false) -> ConnectionDiagnosis {
        let problem: ConnectionDiagnosis.Problem
        if reachable == true {
            problem = .unknown
        } else if !isLocal {
            problem = reachable == false ? .serviceUnreachable : .unknown
        } else if hasVPN == false || (hasVPN == true && loopback == false) {
            problem = networkUnavailable ? .networkUnavailable : (hasVPN == false ? .noVPN : .vpnUnresponsive)
        } else if cellular {
            problem = .cellular
        } else if loopback == true && reachable == false {
            problem = .serviceUnreachable
        } else {
            problem = .unknown
        }
        return ConnectionDiagnosis(problem: problem, isLocal: isLocal)
    }

    static func connectedNotice(targetIP: String, conditions: NetworkConditions?) -> String? {
        guard targetIP == DeviceConnectionContext.defaultTargetIPAddress,
              let conditions, !conditions.wifi, !conditions.cellular else { return nil }
        return String(localized: "Connected over Airplane Mode. You can now disable Airplane Mode if you wish, StikDebug will remain connected.")
    }

    static func networkConditions() -> NetworkConditions? {
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "com.stik.connectionNetworkCheck")
        let completion = DispatchSemaphore(value: 0)
        var conditions: NetworkConditions?
        monitor.pathUpdateHandler = { path in
            conditions = NetworkConditions(wifi: path.usesInterfaceType(.wifi), cellular: path.usesInterfaceType(.cellular))
            completion.signal()
        }
        monitor.start(queue: queue)
        _ = completion.wait(timeout: .now() + 0.5)
        monitor.cancel()
        return queue.sync { conditions }
    }

    private static func hasActiveTunnel() -> Bool? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return nil }
        defer { freeifaddrs(first) }
        var current = first
        while let interface = current {
            defer { current = interface.pointee.ifa_next }
            guard String(cString: interface.pointee.ifa_name).hasPrefix("utun"),
                  interface.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  let address = interface.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            return true
        }
        return false
    }

    private static func testLoopback(targetIP: String) -> Bool {
        // The VPN's loopback route should deliver this TCP connection back to the device.
        guard let listener = try? NWListener(using: .tcp) else { return false }
        let queue = DispatchQueue(label: "com.stik.connectionLoopbackCheck")
        let completion = DispatchSemaphore(value: 0)
        let nonce = Data(UUID().uuidString.utf8)
        var outgoing: NWConnection?
        var incoming: NWConnection?
        var verified = false

        listener.newConnectionHandler = { connection in
            guard incoming == nil else {
                connection.cancel()
                return
            }
            incoming = connection
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: nonce.count, maximumLength: nonce.count) { data, _, _, _ in
                verified = data == nonce
                completion.signal()
            }
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                guard let port = listener.port else {
                    completion.signal()
                    return
                }
                let connection = NWConnection(host: NWEndpoint.Host(targetIP), port: port, using: .tcp)
                outgoing = connection
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        connection.send(content: nonce, completion: .contentProcessed { error in
                            if error != nil { completion.signal() }
                        })
                    case .failed:
                        completion.signal()
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            case .failed:
                completion.signal()
            default:
                break
            }
        }
        listener.start(queue: queue)
        _ = completion.wait(timeout: .now() + 1)
        return queue.sync {
            outgoing?.stateUpdateHandler = nil
            outgoing?.cancel()
            incoming?.cancel()
            listener.stateUpdateHandler = nil
            listener.newConnectionHandler = nil
            listener.cancel()
            return verified
        }
    }

    private static func testService(targetIP: String, port: UInt16) -> Bool {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { return false }
        let queue = DispatchQueue(label: "com.stik.connectionServiceCheck")
        let completion = DispatchSemaphore(value: 0)
        let connection = NWConnection(host: NWEndpoint.Host(targetIP), port: endpointPort, using: .tcp)
        var reachable = false
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                reachable = true
                completion.signal()
            case .failed:
                completion.signal()
            default: break
            }
        }
        connection.start(queue: queue)
        _ = completion.wait(timeout: .now() + 1.5)
        connection.cancel()
        return queue.sync { reachable }
    }
}
