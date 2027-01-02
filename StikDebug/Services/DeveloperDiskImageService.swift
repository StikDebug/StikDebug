//
//  DeveloperDiskImageService.swift
//  StikDebug
//

import Foundation
import StikCore

typealias DeveloperDiskImage = DiskImage

extension DiskImage {
    init(productType: String, majorVersion: Int, minorVersion: Int) throws {
        let isTV = productType.hasPrefix("AppleTV")
        guard isTV || ["iPhone", "iPad", "iPod"].contains(where: { productType.hasPrefix($0) }) else {
            throw DDIDownloadError.unsupportedDevice
        }
        self.init(isTV: isTV, major: majorVersion, minor: minorVersion)
    }
}

actor DeveloperDiskImageService {
    static let shared = DeveloperDiskImageService()

    private let directoryURL = URL.documentsDirectory.appendingPathComponent("DDI", isDirectory: true)
    private let fileManager = FileManager.default
    private var downloads: [DeveloperDiskImage: Task<URL, Error>] = [:]

    func withFiles(
        for image: DeveloperDiskImage,
        perform: @Sendable (URL) throws -> Void
    ) async throws {
        var directory = try await prepare(image)
        while let download = downloads[image] {
            directory = try await download.value
        }
        try perform(directory)
    }

    func redownload(_ image: DeveloperDiskImage, progressHandler: ((Double, String) -> Void)?) async throws {
        _ = try await prepare(image, replace: true, progressHandler: progressHandler)
    }

    private func prepare(
        _ image: DeveloperDiskImage, replace: Bool = false,
        progressHandler: ((Double, String) -> Void)? = nil
    ) async throws -> URL {
        if replace {
            while let download = downloads[image] {
                _ = try? await download.value
            }
        } else if let download = downloads[image] {
            return try await download.value
        }

        let task = Task {
            defer { downloads[image] = nil }
            return try await downloadFiles(for: image, replace: replace, progressHandler: progressHandler)
        }
        downloads[image] = task
        return try await task.value
    }

    private func downloadFiles(
        for image: DeveloperDiskImage, replace: Bool,
        progressHandler: ((Double, String) -> Void)?
    ) async throws -> URL {
        let directory = directoryURL.appendingPathComponent(image.directoryName, isDirectory: true)
        if replace {
            progressHandler?(0, String(localized: "Removing existing DDI files..."))
            if fileManager.fileExists(atPath: directory.path) {
                try fileManager.removeItem(at: directory)
            }
        }
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let obsoleteDirectory = directoryURL.deletingLastPathComponent().appendingPathComponent("DDI_Cryptex")
        if fileManager.fileExists(atPath: obsoleteDirectory.path) {
            try fileManager.removeItem(at: obsoleteDirectory)
        }
        try migrateLegacyFiles(for: image, to: directory, discard: replace)

        let files = image.files(in: directory)
        let total = Double(files.count + 1)
        for (index, file) in files.enumerated() {
            let destination = directory.appendingPathComponent(file.url.lastPathComponent)
            guard !fileManager.fileExists(atPath: destination.path) else { continue }

            progressHandler?(Double(index + 1) / total, String(localized: "Downloading \(file.name)..."))
            try await DiskImage.download(file.url, to: destination)
        }
        progressHandler?(1, String(localized: "DDI download complete."))
        return directory
    }

    private func migrateLegacyFiles(for image: DeveloperDiskImage, to directory: URL, discard: Bool) throws {
        let marker = directoryURL.appendingPathComponent("MountMethod")
        let defaults = UserDefaults.standard
        let method = defaults.string(forKey: "DDIMountMethod") ?? (try? String(contentsOf: marker, encoding: .utf8))
        guard !image.isAppleTV, method == (image.usesCryptex ? "cryptex" : "personalized") else { return }

        for file in image.files(in: directory) {
            let source = directoryURL.appendingPathComponent(file.url.lastPathComponent)
            guard fileManager.fileExists(atPath: source.path) else { continue }
            let destination = directory.appendingPathComponent(file.url.lastPathComponent)
            if discard || fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: source)
            } else {
                try fileManager.moveItem(at: source, to: destination)
            }
        }
        if fileManager.fileExists(atPath: marker.path) {
            try fileManager.removeItem(at: marker)
        }
        defaults.removeObject(forKey: "DDIMountMethod")
    }
}

enum DDIDownloadError: LocalizedError {
    case unsupportedDevice
    case invalidDeviceVersion
    case connectToTarget

    var errorDescription: String? {
        switch self {
        case .unsupportedDevice:
            return "This device type does not have a supported developer disk image."
        case .invalidDeviceVersion:
            return "Could not determine the target device's OS version."
        case .connectToTarget:
            return "Connect to the target device before downloading its developer disk image."
        }
    }
}

func redownloadDDI(progressHandler: ((Double, String) -> Void)? = nil) async throws {
    let configuration = DeviceConnectionContext.Configuration()
    let isConnected = await MainActor.run {
        TunnelManager.shared.isConnected && TunnelManager.shared.connectedConfiguration == configuration
    }
    let image: DeveloperDiskImage
    if isConnected {
        image = try await Task.detached {
            try JITEnableContext.shared.developerDiskImage(for: configuration)
        }.value
    } else {
        guard configuration.targetIPAddress == DeviceConnectionContext.defaultTargetIPAddress else {
            throw DDIDownloadError.connectToTarget
        }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        image = try DeveloperDiskImage(productType: "iPhone", majorVersion: version.majorVersion, minorVersion: version.minorVersion)
    }
    try await DeveloperDiskImageService.shared.redownload(image, progressHandler: progressHandler)
    await MainActor.run {
        MountingProgress.shared.pubMount()
    }
}
