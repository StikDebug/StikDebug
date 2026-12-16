//
//  AppIconRepository.swift
//  StikDebug
//

import CryptoKit
import SwiftUI
import UIKit

enum AppIconRepository {
    private static let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 2_000
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    private static let diskQueue = DispatchQueue(label: "com.stik.iconcache.disk", qos: .utility)
    private static let fetchSemaphore = AsyncSemaphore(permits: 4)
    private static let registry = IconFetchRegistry()
    private static let appGroupIdentifier = "group.com.stik.sj"

    static func cachedImage(for bundleID: String, targetIP: String) -> UIImage? {
        memory.object(forKey: cacheKey(for: bundleID, targetIP: targetIP) as NSString)
    }

    static func image(for bundleID: String, configuration: DeviceConnectionContext.Configuration) async -> UIImage? {
        let key = cacheKey(for: bundleID, targetIP: configuration.targetIPAddress)
        if let memoryImage = memory.object(forKey: key as NSString) {
            return memoryImage
        }

        if let diskImage = await loadFromDisk(cacheKey: key) {
            storeInMemory(diskImage, cacheKey: key)
            return diskImage
        }

        return await fetchAndStore(bundleID: bundleID, configuration: configuration, cacheKey: key)
    }

    static func prefetch(bundleIDs: [String]) {
        let configuration = DeviceConnectionContext.Configuration()
        for bundleID in Set(bundleIDs) {
            Task.detached(priority: .utility) {
                _ = await image(for: bundleID, configuration: configuration)
            }
        }
    }

    private static func fetchAndStore(
        bundleID: String, configuration: DeviceConnectionContext.Configuration, cacheKey: String
    ) async -> UIImage? {
        let task = await registry.task(for: cacheKey) {
            Task.detached(priority: .utility) {
                await fetchSemaphore.acquire()

                let result: UIImage?
                if let fetched = await fetchFromSource(bundleID: bundleID, configuration: configuration) {
                    let prepared = prepareForDisplay(fetched)
                    store(prepared, cacheKey: cacheKey)
                    result = prepared
                } else {
                    result = nil
                }

                await fetchSemaphore.release()
                await registry.clear(cacheKey: cacheKey)
                return result
            }
        }

        return await task.value
    }

    private static func fetchFromSource(
        bundleID: String, configuration: DeviceConnectionContext.Configuration
    ) async -> UIImage? {
        await withCheckedContinuation { continuation in
            AppStoreIconFetcher.getIcon(for: bundleID, configuration: configuration) { image in
                continuation.resume(returning: image)
            }
        }
    }

    private static func cacheKey(for bundleID: String, targetIP: String) -> String {
        guard targetIP != DeviceConnectionContext.defaultTargetIPAddress else { return bundleID }
        let targetHash = SHA256.hash(data: Data(targetIP.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(targetHash).\(bundleID)"
    }

    private static func loadFromDisk(cacheKey: String) async -> UIImage? {
        let imageScale = await MainActor.run { UIScreen.main.scale }

        return await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
            diskQueue.async {
                guard let url = iconURL(for: cacheKey),
                      FileManager.default.fileExists(atPath: url.path) else {
                    continuation.resume(returning: nil)
                    return
                }

                guard let data = try? Data(contentsOf: url) else {
                    try? FileManager.default.removeItem(at: url)
                    continuation.resume(returning: nil)
                    return
                }

                guard let image = UIImage(data: data, scale: imageScale) else {
                    try? FileManager.default.removeItem(at: url)
                    continuation.resume(returning: nil)
                    return
                }

                continuation.resume(returning: prepareForDisplay(image))
            }
        }
    }

    private static func store(_ image: UIImage, cacheKey: String) {
        storeInMemory(image, cacheKey: cacheKey)
        storeOnDisk(image, cacheKey: cacheKey)
    }

    private static func storeInMemory(_ image: UIImage, cacheKey: String) {
        memory.setObject(image, forKey: cacheKey as NSString, cost: memoryCost(for: image))
    }

    private static func storeOnDisk(_ image: UIImage, cacheKey: String) {
        diskQueue.async {
            guard let url = iconURL(for: cacheKey),
                  let data = image.pngData() else {
                return
            }

            try? data.write(to: url, options: .atomic)
        }
    }

    private static func iconURL(for cacheKey: String) -> URL? {
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier),
              let fileName = cacheFileName(for: cacheKey) else {
            return nil
        }

        let directory = container.appendingPathComponent("icons", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        return directory.appendingPathComponent(fileName)
    }

    private static func cacheFileName(for cacheKey: String) -> String? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        let sanitized = String(cacheKey.unicodeScalars.map { scalar in
            allowed.contains(scalar) ? Character(scalar) : "_"
        })

        guard !sanitized.isEmpty else {
            return nil
        }

        return "\(sanitized).png"
    }

    private static func memoryCost(for image: UIImage) -> Int {
        let width = Int(image.size.width * image.scale)
        let height = Int(image.size.height * image.scale)
        return max(width * height * 4, 1)
    }

    private static func prepareForDisplay(_ image: UIImage) -> UIImage {
        image.preparingForDisplay() ?? image
    }
}

@MainActor
final class IconLoader: ObservableObject {
    @Published private(set) var image: UIImage?

    private let bundleID: String
    private var configuration: DeviceConnectionContext.Configuration
    private var didStart = false

    init(bundleID: String) {
        self.bundleID = bundleID
        configuration = .init()
        image = AppIconRepository.cachedImage(for: bundleID, targetIP: configuration.targetIPAddress)
        didStart = image != nil
    }

    func beginLoading() {
        let target = DeviceConnectionContext.Configuration()
        if configuration != target {
            configuration = target
            image = AppIconRepository.cachedImage(for: bundleID, targetIP: target.targetIPAddress)
            didStart = image != nil
        }
        guard !didStart else { return }

        didStart = true
        Task { [weak self, bundleID] in
            let resolved = await AppIconRepository.image(for: bundleID, configuration: target)
            guard let self, self.configuration == target, DeviceConnectionContext.Configuration() == target else { return }
            if let resolved {
                withAnimation(.linear(duration: 0.12)) {
                    self.image = resolved
                }
            } else {
                self.didStart = false
            }
        }
    }
}

private actor IconFetchRegistry {
    private var tasks: [String: Task<UIImage?, Never>] = [:]

    func task(for cacheKey: String, create: () -> Task<UIImage?, Never>) -> Task<UIImage?, Never> {
        if let existing = tasks[cacheKey] {
            return existing
        }

        let task = create()
        tasks[cacheKey] = task
        return task
    }

    func clear(cacheKey: String) {
        tasks[cacheKey] = nil
    }
}

private actor AsyncSemaphore {
    private var permits: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(permits: Int) {
        self.permits = permits
    }

    func acquire() async {
        if permits > 0 {
            permits -= 1
            return
        }

        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func release() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()
        } else {
            permits += 1
        }
    }
}
