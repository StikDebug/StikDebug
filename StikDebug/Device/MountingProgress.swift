//
//  MountingProgress.swift
//  StikDebug
//

import Foundation

final class MountingProgress: ObservableObject {
    static let shared = MountingProgress()

    @Published private(set) var isMounting = false
    @Published private var mountedConnectionID: UUID?

    var coolisMounted: Bool {
        TunnelManager.shared.isConnected && mountedConnectionID != nil &&
            mountedConnectionID == TunnelManager.shared.connectionID
    }

    private init() {}

    func pubMount() {
        let tunnel = TunnelManager.shared
        guard !isMounting, tunnel.isConnected,
              let configuration = tunnel.connectedConfiguration,
              let connectionID = tunnel.connectionID, mountedConnectionID != connectionID else { return }

        isMounting = true
        Task.detached(priority: .utility) {
            let result: Result<Void, Error>
            do {
                try await prepareDeveloperDiskImage(for: configuration, connectionID: connectionID)
                result = .success(())
            } catch {
                result = .failure(error)
            }
            await MainActor.run {
                self.isMounting = false
                guard tunnel.isConnected, tunnel.connectionID == connectionID else {
                    self.pubMount()
                    return
                }

                switch result {
                case .success:
                    self.mountedConnectionID = connectionID
                case .failure(is CancellationError):
                    break
                case .failure(let error):
                    let message = error.localizedDescription
                    LogManager.shared.addErrorLog("Failed to mount DDI: \(message)")
                    showAlert(title: "DDI Mount Failed".localized, message: message, showOk: true, showTryAgain: true) { shouldTryAgain in
                        if shouldTryAgain {
                            self.pubMount()
                        }
                    }
                }
            }
        }
    }
}
