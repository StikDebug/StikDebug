//
//  StikDebugApp.swift
//  StikDebug
//
//  Created by Stephen on 3/26/25.
//

import SwiftUI

@main
struct StikDebugApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var shouldAttemptTunnelReconnect = false

    init() {
        AppBootstrapper.configure()
        KeepAliveLiveActivity.endActiveSessions()
    }

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .task {
                    await downloadMissingDeveloperDiskImageFiles()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    handleScenePhaseChange(newPhase)
                }
        }
    }

    private func handleScenePhaseChange(_ newPhase: ScenePhase) {
        switch newPhase {
        case .background:
            shouldAttemptTunnelReconnect = true
        case .active:
            KeepAliveLiveActivity.endVPNHandoff()
            if KeepAliveMethod.current == .liveActivities, !KeepAliveLiveActivity.isAvailable {
                KeepAliveMethod.select(.silentAudio)
            }
            let pairingFileRemoved = TunnelManager.shared.isConnected &&
                !FileManager.default.fileExists(atPath: PairingFileStore.url.path)
            let shouldRefreshConnection = shouldAttemptTunnelReconnect
            if shouldRefreshConnection || pairingFileRemoved {
                shouldAttemptTunnelReconnect = false
                startTunnelInBackground(showErrorUI: false, reconnect: shouldRefreshConnection)
            }
        default:
            break
        }
    }

    private func downloadMissingDeveloperDiskImageFiles() async {
        do {
            try await DeveloperDiskImageService.shared.downloadMissingFiles()
            MountingProgress.shared.pubMount()
        } catch {
            await MainActor.run {
                showAlert(
                    title: "An Error has Occurred".localized,
                    message: "[Download DDI Error]: \(error.localizedDescription)",
                    showOk: true
                )
            }
        }
    }
}
