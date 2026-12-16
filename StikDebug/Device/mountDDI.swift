//
//  mountDDI.swift
//
//  Created by Stossy11 on 29/03/2025.
//

import Foundation

func prepareDeveloperDiskImage(for configuration: DeviceConnectionContext.Configuration, connectionID: UUID) async throws {
    let context = JITEnableContext.shared
    let image = try context.developerDiskImage(for: configuration)
    guard try !context.isDeveloperDiskImageMounted(image, configuration: configuration) else { return }

    try await DeveloperDiskImageService.shared.withFiles(for: image) { directory in
        let isCurrentConnection = DispatchQueue.main.sync {
            TunnelManager.shared.isConnected && TunnelManager.shared.connectionID == connectionID
        }
        guard isCurrentConnection else { throw CancellationError() }

        do {
            try context.mountDeveloperDiskImage(image, from: directory, configuration: configuration)
        } catch {
            if (try? context.isDeveloperDiskImageMounted(image, configuration: configuration)) != true {
                throw error
            }
        }
    }
}
