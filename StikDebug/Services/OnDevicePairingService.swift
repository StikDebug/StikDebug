import Combine
import Darwin
import Foundation
import Network
import UIKit
import StikCore

enum OnDevicePairingPhase: Equatable {
    case idle
    case discovering
    case waiting
    case appleTVPIN
    case success(name: String, model: String, isLocal: Bool)
    case failed(String)

    var isRunning: Bool {
        switch self {
        case .discovering, .waiting, .appleTVPIN:
            return true
        default:
            return false
        }
    }
}

enum OnDevicePairingMode: Equatable {
    case localDevice
    case otherDevice
    case appleTV
}

@MainActor
final class OnDevicePairingService: ObservableObject {
    static let shared = OnDevicePairingService()

    @Published private(set) var phase: OnDevicePairingPhase = .idle
    @Published private(set) var mode: OnDevicePairingMode?
    @Published private(set) var appleTVDevices: [AppleTVPairingDevice] = []
    @Published private(set) var selectedAppleTVName: String?
    @Published private(set) var exportURL: URL?
    private(set) var placementTarget: PairingPlacementTarget?

    private let localNetwork = PairingLocalNetworkAuthorization()
    private let appleTVDiscovery = AppleTVPairingDiscovery()
    private var netService: NetService?
    private var listenerFD: Int32 = -1
    private var operationID: UUID?
    private var phoneOperationID: UUID?
    private var appleTVPINSession: AppleTVPINSession?
    private var exportDirectory: URL?
    private var keepAliveRunning = false
    private var pairingActivity: KeepAliveLiveActivity.Session?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    let hostname = "StikDebug"

    private init() {
        appleTVDiscovery.onUpdate = { [weak self] devices in
            self?.appleTVDevices = devices
        }
    }

    func start(discoverAppleTVs: Bool = true, advertisePhone: Bool = true) {
        guard phase == .idle else { return }

        clearExport()
        mode = nil
        let operationID = UUID()
        self.operationID = operationID
        phoneOperationID = advertisePhone ? operationID : nil
        phase = .discovering
        if advertisePhone, #available(iOS 27.0, *) {
            startPairingActivity()
            startKeepAlive()
        }

        Task {
            guard await localNetwork.request() else {
                guard self.operationID == operationID else { return }
                self.operationID = nil
                self.phoneOperationID = nil
                self.endPairingActivity()
                self.stopKeepAlive()
                self.phase = .failed("Local Network permission is required. Enable it in Settings, then try again.")
                return
            }

            guard self.operationID == operationID else { return }

            if discoverAppleTVs {
                self.appleTVDiscovery.start()
            }
            if advertisePhone {
                self.runPairing(operationID: operationID)
            }
        }
    }

    func pairAppleTV(_ device: AppleTVPairingDevice) {
        guard phase == .discovering, let operationID else { return }
        let hostname = self.hostname
        mode = .appleTV
        selectedAppleTVName = device.name
        phase = .waiting
        appleTVDiscovery.stop()
        phoneOperationID = nil
        stopAdvertising()
        closeListener()
        endPairingActivity()
        stopKeepAlive()

        let session = AppleTVPINSession { [weak self] in
            guard self?.operationID == operationID else { return }
            self?.phase = .appleTVPIN
        }
        appleTVPINSession = session

        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.performAppleTVPairing(device: device, session: session, hostname: hostname) {
                DispatchQueue.main.sync { self.operationID == operationID }
            }
            DispatchQueue.main.async {
                guard self.operationID == operationID else { return }
                self.operationID = nil
                self.appleTVPINSession = nil
                self.finish(result)
            }
        }
    }

    func submitAppleTVPIN(_ pin: String) {
        guard mode == .appleTV, phase == .appleTVPIN,
              pin.count == 6, pin.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return }
        appleTVPINSession?.submit(pin)
        phase = .waiting
    }

    func cancel() {
        operationID = nil
        phoneOperationID = nil
        appleTVDiscovery.stop()
        appleTVPINSession?.cancel()
        appleTVPINSession = nil
        appleTVDevices = []
        selectedAppleTVName = nil
        stopAdvertising()
        closeListener()
        endPairingActivity()
        stopKeepAlive()
        clearExport()
        mode = nil
        phase = .idle
    }

    func reset() {
        guard !phase.isRunning else { return }
        clearExport()
        mode = nil
        selectedAppleTVName = nil
        appleTVDevices = []
        phase = .idle
    }

    private func runPairing(operationID: UUID) {
        let hostname = self.hostname

        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.performPairing(hostname: hostname, listenerReady: { fd, serviceID, txt in
                DispatchQueue.main.sync {
                    guard self.phoneOperationID == operationID else {
                        return false
                    }
                    self.listenerFD = Darwin.dup(fd)
                    self.startAdvertising(serviceID: serviceID, port: Self.listenerPort(fd), txt: txt)
                    return true
                }
            }, peerConnected: { isLocal in
                DispatchQueue.main.sync {
                    guard self.phoneOperationID == operationID else { return false }
                    self.mode = isLocal ? .localDevice : .otherDevice
                    self.phase = .waiting
                    KeepAliveLiveActivity.update(self.pairingActivity, work: .pairingConfirmation)
                    self.appleTVDiscovery.stop()
                    if !isLocal {
                        self.endBackgroundTask()
                        if KeepAliveMethod.current != .liveActivities {
                            self.stopKeepAlive()
                        }
                    }
                    return true
                }
            }, isActive: {
                DispatchQueue.main.sync { self.phoneOperationID == operationID }
            })

            DispatchQueue.main.async {
                guard self.phoneOperationID == operationID else { return }
                self.operationID = nil
                self.phoneOperationID = nil
                self.closeListener()
                self.stopAdvertising()

                self.finish(result)
            }
        }
    }

    private func finish(_ result: OnDevicePairingResult) {
        stopKeepAlive()
        switch result {
        case .success(let device):
            endPairingActivity(completion: .paired)
            exportURL = device.exportURL
            exportDirectory = device.exportDirectory
            placementTarget = device.address.map {
                PairingPlacementTarget(pairingFileURL: device.exportURL, address: $0, hostname: hostname)
            }
            phase = .success(name: device.name, model: device.model, isLocal: device.isLocal)
            if device.isLocal {
                NotificationCenter.default.post(name: .pairingFileImported, object: nil)
            }
        case .failure(let message):
            endPairingActivity()
            phase = .failed(message)
        }
    }

    private func clearExport() {
        if let exportDirectory {
            try? FileManager.default.removeItem(at: exportDirectory)
        }
        exportDirectory = nil
        exportURL = nil
        placementTarget = nil
    }

    nonisolated private static func performPairing(
        hostname: String,
        listenerReady: (Int32, String, [String: Data]) -> Bool,
        peerConnected: (Bool) -> Bool,
        isActive: () -> Bool
    ) -> OnDevicePairingResult {
        var host: OpaquePointer?
        var serviceIDPointer: UnsafeMutablePointer<CChar>?
        var txtPointer: UnsafeMutablePointer<UInt8>?
        var txtLength: UInt = 0
        var hostAltIRK = [UInt8](repeating: 0, count: 16)

        let prepareError = hostAltIRK.withUnsafeMutableBufferPointer { buffer in
            hostname.withCString { name in
                "Mac17,7".withCString { model in
                    pairable_host_prepare(
                        name,
                        model,
                        true,
                        &host,
                        &serviceIDPointer,
                        &txtPointer,
                        &txtLength,
                        buffer.baseAddress
                    )
                }
            }
        }

        if let prepareError {
            return .failure(consumePairingError(prepareError, fallback: "Failed to prepare pairing host"))
        }

        guard let host, let serviceIDPointer, let txtPointer else {
            pairable_host_free(host)
            idevice_string_free(serviceIDPointer)
            idevice_data_free(txtPointer, UInt(txtLength))
            return .failure("Pairing host did not return its Bonjour information.")
        }

        defer {
            pairable_host_free(host)
            idevice_string_free(serviceIDPointer)
            idevice_data_free(txtPointer, UInt(txtLength))
        }

        let serviceID = String(cString: serviceIDPointer)
        let txtData = Data(bytes: txtPointer, count: Int(txtLength))
        guard let txt = bonjourTXT(from: txtData) else {
            return .failure("Pairing host returned invalid Bonjour information.")
        }

        let listener: Int32
        do {
            listener = try makeListener()
        } catch {
            return .failure("Failed to start pairing listener: \(error.localizedDescription)")
        }
        defer { Darwin.close(listener) }

        guard listenerReady(listener, serviceID, txt) else {
            return .failure("Pairing was cancelled.")
        }

        let connection = Darwin.accept(listener, nil, nil)
        guard connection >= 0 else {
            return .failure(errno == EBADF ? "Pairing was cancelled." : "Failed to accept pairing connection: \(posixMessage())")
        }
        defer { Darwin.close(connection) }
        guard let phone = phoneAddress(for: connection), peerConnected(phone.1) else {
            return .failure("Pairing was cancelled or the device address was unavailable.")
        }
        let peerAddress = phone.0
        let isLocal = phone.1

        var peer: UnsafeMutablePointer<RpPairingPeerDeviceC>?
        var pairingFile: OpaquePointer?
        let ffiError = pairable_host_accept_fd(
            host,
            connection,
            { _, _ in },
            nil,
            &peer,
            &pairingFile
        )
        if let ffiError {
            return .failure(consumePairingError(ffiError, fallback: "Pairing failed"))
        }

        guard let pairingFile else {
            rppairing_peer_device_free(peer)
            return .failure("Pairing completed without returning a pairing file.")
        }
        defer {
            rp_pairing_file_free(pairingFile)
            rppairing_peer_device_free(peer)
        }

        guard isActive() else { return .failure("Pairing was cancelled.") }
        if !isLocal {
            let discoveredAddress: Data
            do {
                let peerData = withUnsafeBytes(of: peerAddress) { Data($0) }
                discoveredAddress = try PairedDeviceDiscovery(address: peerData).resolve()
            } catch {
                return .failure(error.localizedDescription)
            }
            var verificationAddress = sockaddr_storage()
            withUnsafeMutableBytes(of: &verificationAddress) { _ = discoveredAddress.copyBytes(to: $0) }
            var verificationFailure = "Failed to confirm the iPhone or iPad pairing."
            var verified = false
            for attempt in 0..<3 {
                guard isActive() else { return .failure("Pairing was cancelled.") }
                var verificationPeer: UnsafeMutablePointer<RpPairingPeerDeviceC>?
                let verificationError = withUnsafePointer(to: &verificationAddress) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                        hostname.withCString { name in
                            rppairing_pair_network(
                                address,
                                socklen_t(discoveredAddress.count),
                                name,
                                pairingFile,
                                nil,
                                nil,
                                &verificationPeer
                            )
                        }
                    }
                }
                rppairing_peer_device_free(verificationPeer)
                if let verificationError {
                    verificationFailure = consumePairingError(verificationError, fallback: verificationFailure)
                    if attempt < 2 {
                        Thread.sleep(forTimeInterval: 0.5)
                    }
                } else {
                    verified = true
                    break
                }
            }
            guard verified else { return .failure(verificationFailure) }
        }

        guard isActive() else { return .failure("Pairing was cancelled.") }
        let name = cString(peer?.pointee.name)
        let model = cString(peer?.pointee.model)
        return savePairingFile(
            pairingFile,
            name: name,
            model: model,
            isLocal: isLocal,
            address: isLocal ? nil : withUnsafeBytes(of: peerAddress) { Data($0) },
            isActive: isActive
        )
    }

    nonisolated private static func phoneAddress(for connection: Int32) -> (sockaddr_in, Bool)? {
        var peer = sockaddr_in()
        var local = sockaddr_in()
        var peerLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        var localLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let peerResult = withUnsafeMutablePointer(to: &peer) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getpeername(connection, $0, &peerLength)
            }
        }
        let localResult = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(connection, $0, &localLength)
            }
        }
        guard peerResult == 0, localResult == 0,
              peer.sin_family == sa_family_t(AF_INET), local.sin_family == sa_family_t(AF_INET) else { return nil }
        return (peer, peer.sin_addr.s_addr == local.sin_addr.s_addr)
    }

    nonisolated private static func performAppleTVPairing(
        device: AppleTVPairingDevice,
        session: AppleTVPINSession,
        hostname: String,
        isActive: () -> Bool
    ) -> OnDevicePairingResult {
        var pairingFile: OpaquePointer?
        if let ffiError = hostname.withCString({ rp_pairing_file_generate($0, &pairingFile) }) {
            return .failure(consumePairingError(ffiError, fallback: "Failed to prepare Apple TV pairing"))
        }
        guard let pairingFile else {
            return .failure("Failed to create an Apple TV pairing file.")
        }
        defer { rp_pairing_file_free(pairingFile) }

        var peer: UnsafeMutablePointer<RpPairingPeerDeviceC>?
        defer { rppairing_peer_device_free(peer) }
        var address = sockaddr_storage()
        guard device.address.count <= MemoryLayout<sockaddr_storage>.size else {
            return .failure("Apple TV returned an invalid network address.")
        }
        withUnsafeMutableBytes(of: &address) { bytes in
            _ = device.address.copyBytes(to: bytes)
        }

        let context = Unmanaged.passUnretained(session).toOpaque()
        let pairError = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                hostname.withCString { name in
                    rppairing_pair_network(
                        socketAddress,
                        socklen_t(device.address.count),
                        name,
                        pairingFile,
                        appleTVPairingPINCallback,
                        context,
                        &peer
                    )
                }
            }
        }
        if let pairError {
            return .failure(consumePairingError(pairError, fallback: "Apple TV pairing failed"))
        }
        guard isActive() else { return .failure("Pairing was cancelled.") }
        let name = cString(peer?.pointee.name)
        return savePairingFile(
            pairingFile,
            name: name.isEmpty ? device.name : name,
            model: cString(peer?.pointee.model),
            isLocal: false,
            address: device.address,
            isActive: isActive
        )
    }

    nonisolated private static func savePairingFile(
        _ pairingFile: OpaquePointer,
        name: String,
        model: String,
        isLocal: Bool,
        address: Data?,
        isActive: () -> Bool
    ) -> OnDevicePairingResult {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = directory.appendingPathComponent(PairingFileStore.fileName)
        var retainDirectory = false
        defer {
            if !retainDirectory {
                try? FileManager.default.removeItem(at: directory)
            }
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return .failure("Failed to prepare pairing file export: \(error.localizedDescription)")
        }
        if let ffiError = fileURL.path.withCString({ rp_pairing_file_write(pairingFile, $0) }) {
            return .failure(consumePairingError(ffiError, fallback: "Failed to save pairing file"))
        }
        guard isActive() else { return .failure("Pairing was cancelled.") }
        if isLocal {
            do {
                try PairingFileStore.replace(with: fileURL)
            } catch {
                return .failure("Failed to store local pairing file: \(error.localizedDescription)")
            }
        } else {
            retainDirectory = true
        }
        return .success(PairedDevice(
            name: name,
            model: model,
            isLocal: isLocal,
            address: address,
            exportURL: isLocal ? PairingFileStore.url : fileURL,
            exportDirectory: isLocal ? nil : directory
        ))
    }

    private func startAdvertising(serviceID: String, port: UInt16, txt: [String: Data]) {
        stopAdvertising()
        let service = NetService(
            domain: "",
            type: "_remotepairing-pairable-host._tcp.",
            name: serviceID,
            port: Int32(port)
        )
        service.setTXTRecord(NetService.data(fromTXTRecord: txt))
        netService = service
        service.publish()
    }

    private func stopAdvertising() {
        netService?.stop()
        netService = nil
    }

    private func closeListener() {
        guard listenerFD >= 0 else { return }
        Darwin.shutdown(listenerFD, SHUT_RDWR)
        Darwin.close(listenerFD)
        listenerFD = -1
    }

    private func startKeepAlive() {
        guard !keepAliveRunning else { return }
        keepAliveRunning = true
        BackgroundAudioManager.shared.requestStart()
        BackgroundLocationManager.shared.requestStart()
    }

    private func stopKeepAlive() {
        guard keepAliveRunning else { return }
        keepAliveRunning = false
        BackgroundAudioManager.shared.requestStop()
        BackgroundLocationManager.shared.requestStop()
    }

    func didOpenPairingSettings() {
        KeepAliveLiveActivity.requestHandoffAlert(pairingActivity)
    }

    private func startPairingActivity() {
        endBackgroundTask()
        pairingActivity = KeepAliveLiveActivity.start(
            .pairingSetup,
            detail: String(localized: "In Settings, go to Privacy & Security → Developer Mode. Then tap “Pair with \(hostname)”.")
        )
        if KeepAliveLiveActivity.isEnabled {
            backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "StikDebugPairing") { [weak self] in
                self?.endBackgroundTask()
            }
        }
    }

    private func endPairingActivity(completion: KeepAliveLiveActivity.Work? = nil) {
        let activityEnd = KeepAliveLiveActivity.end(pairingActivity, completion: completion)
        pairingActivity = nil
        if let activityEnd, completion != nil, backgroundTaskID != .invalid {
            let taskID = backgroundTaskID
            Task { [weak self] in
                await activityEnd.value
                guard let self, self.backgroundTaskID == taskID else { return }
                self.endBackgroundTask()
            }
        } else {
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    nonisolated private static func makeListener() throws -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }

        var reuseAddress: Int32 = 1
        guard Darwin.setsockopt(
            fd,
            SOL_SOCKET,
            SO_REUSEADDR,
            &reuseAddress,
            socklen_t(MemoryLayout.size(ofValue: reuseAddress))
        ) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            Darwin.close(fd)
            throw error
        }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: INADDR_ANY)

        let bindResult = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0, Darwin.listen(fd, 1) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            Darwin.close(fd)
            throw error
        }

        return fd
    }

    nonisolated private static func listenerPort(_ fd: Int32) -> UInt16 {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &length)
            }
        }
        return result == 0 ? UInt16(bigEndian: address.sin_port) : 0
    }

    nonisolated private static func bonjourTXT(from data: Data) -> [String: Data]? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil),
              let dictionary = plist as? [String: Any] else {
            return nil
        }

        return dictionary.reduce(into: [:]) { result, entry in
            if let value = entry.value as? String {
                result[entry.key] = Data(value.utf8)
            } else if let value = entry.value as? Data {
                result[entry.key] = value
            } else if let value = entry.value as? NSNumber {
                result[entry.key] = Data(value.stringValue.utf8)
            }
        }
    }
}

private struct PairedDevice {
    let name: String
    let model: String
    let isLocal: Bool
    let address: Data?
    let exportURL: URL
    let exportDirectory: URL?
}

private enum OnDevicePairingResult {
    case success(PairedDevice)
    case failure(String)
}

struct AppleTVPairingDevice: Identifiable, Sendable {
    let id: String
    let name: String
    let address: Data
}

@MainActor
private final class AppleTVPairingDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    var onUpdate: (([AppleTVPairingDevice]) -> Void)?

    private let browser = NetServiceBrowser()
    private var services: [String: NetService] = [:]
    private var devices: [String: AppleTVPairingDevice] = [:]
    private var isBrowsing = false

    override init() {
        super.init()
        browser.delegate = self
    }

    func start() {
        isBrowsing = true
        browser.searchForServices(ofType: "_remotepairing-manual-pairing._tcp.", inDomain: "local.")
    }

    func stop() {
        isBrowsing = false
        browser.stop()
        for service in services.values {
            service.stop()
        }
        services.removeAll()
        devices.removeAll()
        onUpdate?([])
    }

    private func identifier(for service: NetService) -> String {
        "\(service.name).\(service.type)\(service.domain)"
    }

    private func update(_ service: NetService) {
        let id = identifier(for: service)
        guard isBrowsing, services[id] === service else { return }
        guard let address = service.addresses?.first(where: { data in
            data.count >= MemoryLayout<sockaddr>.size &&
                (data[1] == UInt8(AF_INET) || data[1] == UInt8(AF_INET6))
        }) else { return }
        let records = service.txtRecordData().map(NetService.dictionary(fromTXTRecord:)) ?? [:]
        let advertisedName = records["name"].flatMap { String(data: $0, encoding: .utf8) }
        devices[id] = AppleTVPairingDevice(
            id: id,
            name: advertisedName.flatMap { $0.isEmpty ? nil : $0 } ?? service.name,
            address: address
        )
        onUpdate?(devices.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        Task { @MainActor in
            guard isBrowsing else { return }
            let id = identifier(for: service)
            services[id] = service
            service.delegate = self
            service.resolve(withTimeout: 6)
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        Task { @MainActor in
            guard isBrowsing else { return }
            let id = identifier(for: service)
            guard services[id] === service else { return }
            services.removeValue(forKey: id)?.stop()
            devices.removeValue(forKey: id)
            onUpdate?(devices.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
        }
    }

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        Task { @MainActor in update(sender) }
    }

    nonisolated func netService(_ sender: NetService, didUpdateTXTRecord data: Data) {
        Task { @MainActor in update(sender) }
    }
}

private final class AppleTVPINSession: @unchecked Sendable {
    private let condition = NSCondition()
    private let onRequest: () -> Void
    private var pin: String?
    private var cancelled = false
    private var returnedPIN: UnsafeMutablePointer<CChar>?

    init(onRequest: @escaping () -> Void) {
        self.onRequest = onRequest
    }

    deinit {
        free(returnedPIN)
    }

    func requestPIN() -> UnsafePointer<CChar>? {
        DispatchQueue.main.async(execute: onRequest)
        condition.lock()
        while pin == nil && !cancelled {
            condition.wait()
        }
        returnedPIN = strdup(pin ?? "")
        condition.unlock()
        return returnedPIN.map { UnsafePointer($0) }
    }

    func submit(_ pin: String) {
        condition.lock()
        self.pin = pin
        condition.signal()
        condition.unlock()
    }

    func cancel() {
        condition.lock()
        cancelled = true
        condition.signal()
        condition.unlock()
    }
}

@MainActor
private final class PairingLocalNetworkAuthorization {
    private var browser: NWBrowser?
    private var listener: NWListener?
    private var continuation: CheckedContinuation<Bool, Never>?

    func request() async -> Bool {
        await withCheckedContinuation { continuation in
            self.continuation = continuation

            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = true

            let listener = try? NWListener(using: parameters)
            listener?.service = NWListener.Service(name: "StikDebugPairingProbe", type: "_stikpairprobe._tcp")
            listener?.newConnectionHandler = { $0.cancel() }
            listener?.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    MainActor.assumeIsolated { self?.finish(false) }
                }
            }
            self.listener = listener

            let browser = NWBrowser(for: .bonjour(type: "_stikpairprobe._tcp", domain: nil), using: parameters)
            browser.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    MainActor.assumeIsolated { self?.finish(false) }
                }
            }
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                if !results.isEmpty {
                    MainActor.assumeIsolated { self?.finish(true) }
                }
            }
            self.browser = browser

            listener?.start(queue: .main)
            browser.start(queue: .main)

            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
                self?.finish(false)
            }
        }
    }

    private func finish(_ authorized: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        browser?.cancel()
        browser = nil
        listener?.cancel()
        listener = nil
        continuation.resume(returning: authorized)
    }
}

private let appleTVPairingPINCallback: @convention(c) (UnsafeMutableRawPointer?) -> UnsafePointer<CChar>? = { context in
    guard let context else { return nil }
    return Unmanaged<AppleTVPINSession>.fromOpaque(context).takeUnretainedValue().requestPIN()
}

private func consumePairingError(
    _ error: UnsafeMutablePointer<IdeviceFfiError>,
    fallback: String
) -> String {
    let message = error.pointee.message.flatMap { String(validatingUTF8: $0) } ?? fallback
    idevice_error_free(error)
    return message
}

private func cString(_ pointer: UnsafeMutablePointer<CChar>?) -> String {
    pointer.flatMap { String(validatingUTF8: $0) } ?? ""
}

private func posixMessage() -> String {
    String(cString: strerror(errno))
}
