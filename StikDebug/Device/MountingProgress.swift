//
//  MountingProgress.swift
//  StikDebug
//

import Foundation
import idevice

final class MountingProgress: ObservableObject {
    static let shared = MountingProgress()

    @Published private(set) var mountingThread: Thread?
    @Published private var mountedConnectionID: UUID?

    var coolisMounted: Bool {
        TunnelManager.shared.isConnected && mountedConnectionID != nil &&
            mountedConnectionID == TunnelManager.shared.connectionID
    }

    private let mountCheckLock = NSLock()
    private var mountCheckInProgress = false
    private let mountLock = NSLock()
    private var mountInProgress = false

    private init() {}

    func checkforMounted() {
        guard TunnelManager.shared.isConnected,
              let connectionID = TunnelManager.shared.connectionID else { return }

        mountCheckLock.lock()
        guard !mountCheckInProgress else {
            mountCheckLock.unlock()
            return
        }
        mountCheckInProgress = true
        mountCheckLock.unlock()

        DispatchQueue.global(qos: .utility).async {
            let status = checkMountStatus()

            self.mountCheckLock.lock()
            self.mountCheckInProgress = false
            self.mountCheckLock.unlock()

            DispatchQueue.main.async {
                if TunnelManager.shared.isConnected, TunnelManager.shared.connectionID == connectionID,
                   status != .unreachable {
                    self.mountedConnectionID = status == .mounted ? connectionID : nil
                }
            }
        }
    }

    func pubMount() {
        guard TunnelManager.shared.isConnected, DeveloperDiskImageService.filesAreReady,
              let configuration = TunnelManager.shared.connectedConfiguration,
              let connectionID = TunnelManager.shared.connectionID else { return }

        mountLock.lock()
        guard !mountInProgress else {
            mountLock.unlock()
            return
        }
        mountInProgress = true
        mountLock.unlock()

        let thread = Thread { [weak self] in
            self?.mount(configuration: configuration, connectionID: connectionID)
        }
        thread.qualityOfService = .background
        thread.name = "mounting"
        DispatchQueue.main.async {
            self.mountingThread = thread
        }
        thread.start()
    }

    private func mount(configuration: DeviceConnectionContext.Configuration, connectionID: UUID) {
        switch checkMountStatus() {
        case .mounted:
            finishMount(connectionID: connectionID) {
                self.mountedConnectionID = connectionID
            }
            return
        case .unreachable:
            finishMount(connectionID: connectionID)
            return
        case .notMounted:
            break
        }

        guard configuration == .init(), isPairing() else {
            finishMount(connectionID: connectionID)
            return
        }

        let mountError = mountDeveloperDiskImage(from: DeveloperDiskImageService.directoryURL.path)
        let mounted = mountError == nil || checkMountStatus() == .mounted
        finishMount(connectionID: connectionID) {
            if mounted {
                self.mountedConnectionID = connectionID
                self.checkforMounted()
            } else if let mountError {
                LogManager.shared.addErrorLog("Failed to mount DDI: \(mountError)")
                showAlert(title: "DDI Mount Failed".localized, message: mountError, showOk: true, showTryAgain: true) { shouldTryAgain in
                    if shouldTryAgain {
                        self.pubMount()
                    }
                }
            }
        }
    }

    private func finishMount(connectionID: UUID, _ completion: @escaping () -> Void = {}) {
        DispatchQueue.main.async {
            self.mountingThread = nil
            self.mountLock.lock()
            self.mountInProgress = false
            self.mountLock.unlock()
            if TunnelManager.shared.connectionID == connectionID, TunnelManager.shared.isConnected {
                completion()
            } else {
                self.pubMount()
            }
        }
    }
}

func isPairing() -> Bool {
    let pairingPath = PairingFileStore.prepareURL().path
    var pairingFile: RpPairingFileHandle?
    let error = rp_pairing_file_read(pairingPath, &pairingFile)
    if error != nil {
        return false
    }
    rp_pairing_file_free(pairingFile)
    return true
}
