//
//  SystemLogStream.swift
//  StikDebug
//
//  Created by Stephen on 09/21/2025.
//

import Foundation

@MainActor
final class SystemLogStream: ObservableObject {
    struct Entry: Identifiable {
        let id = UUID()
        let timestamp: Date
        let message: String
        let raw: String
        let searchableRaw: String

        init(timestamp: Date, message: String, raw: String) {
            self.timestamp = timestamp
            self.message = message
            self.raw = raw
            self.searchableRaw = raw.lowercased()
        }
    }

    @Published private(set) var entries: [Entry] = []
    @Published var lastError: String? = nil
    @Published private(set) var isStreaming: Bool = false
    @Published private(set) var isPaused: Bool = false
    @Published var updateInterval: TimeInterval = 0 {
        didSet {
            if updateInterval < 0 { updateInterval = 0 }
            flushTimer?.invalidate()
            flushTimer = nil
            if !isPaused && !pendingEntries.isEmpty {
                if updateInterval == 0 {
                    flushAllPending()
                } else {
                    scheduleFlushIfNeeded()
                }
            }
        }
    }

    /// The lowercased "Filter logs" text. While it is set, trimming drops the
    /// oldest entries that don't match it before any that do, so matches
    /// outlive the lines around them.
    var filterQuery: String = ""

    private let maxEntries = 1500
    /// How far pendingEntries may grow past maxEntries before it is trimmed,
    /// so a paused stream doesn't rescan every buffered line on each new one.
    private let pendingTrimSlack = 256
    private var pendingEntries: [Entry] = []
    private var flushTimer: Timer?
    private var retryTimer: Timer?
    private var batchTimer: Timer?
    private static let batchInterval: TimeInterval = 0.1

    func start() {
        retryTimer?.invalidate()
        retryTimer = nil
        guard !isStreaming else {
            if isPaused { resume() }
            return
        }
        isStreaming = true
        isPaused = false
        lastError = nil
        startBatchTimer()

        JITEnableContext.shared.startSyslogRelay(handler: { [weak self] line in
            Task { @MainActor [weak self] in
                self?.handleLine(line)
            }
        }, onError: { [weak self] error in
            Task { @MainActor [weak self] in
                self?.handleError(error)
            }
        })
    }

    func stop() {
        guard isStreaming else { return }
        isStreaming = false
        isPaused = false
        JITEnableContext.shared.stopSyslogRelay()
        flushTimer?.invalidate()
        flushTimer = nil
        batchTimer?.invalidate()
        batchTimer = nil
        pendingEntries.removeAll()
        retryTimer?.invalidate()
        retryTimer = nil
    }

    func clear() {
        entries.removeAll()
        pendingEntries.removeAll()
        flushTimer?.invalidate()
        flushTimer = nil
        retryTimer?.invalidate()
        retryTimer = nil
    }

    func togglePause() {
        isPaused ? resume() : pause()
    }

    func pause() {
        guard !isPaused else { return }
        isPaused = true
        flushTimer?.invalidate()
        flushTimer = nil
    }

    func resume() {
        guard isPaused else { return }
        isPaused = false
        if updateInterval == 0 {
            flushAllPending()
        } else {
            scheduleFlushIfNeeded()
        }
    }

    private func handleLine(_ line: String) {
        guard isStreaming else { return }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let entry = Entry(timestamp: Date(), message: prettify(line: trimmed), raw: trimmed)
        pendingEntries.append(entry)
        if pendingEntries.count > maxEntries + pendingTrimSlack {
            pendingEntries = trimToLimit(pendingEntries)
        }
        // Batching is handled by batchTimer / scheduleFlushIfNeeded
        if updateInterval > 0 {
            scheduleFlushIfNeeded()
        }
    }

    private func handleError(_ error: NSError?) {
        isStreaming = false
        isPaused = false
        flushTimer?.invalidate()
        flushTimer = nil
        batchTimer?.invalidate()
        batchTimer = nil
        lastError = error?.localizedDescription ?? "System log stream stopped"
        scheduleAutoRetry()
    }

    private func startBatchTimer() {
        batchTimer?.invalidate()
        batchTimer = Timer.scheduledTimer(withTimeInterval: Self.batchInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard !self.isPaused, self.updateInterval == 0, !self.pendingEntries.isEmpty else { return }
                self.flushAllPending()
            }
        }
        if let batchTimer {
            RunLoop.main.add(batchTimer, forMode: .common)
        }
    }

    private func flushAllPending() {
        guard !pendingEntries.isEmpty else { return }
        var all = entries
        all.append(contentsOf: pendingEntries)
        pendingEntries.removeAll()
        entries = trimToLimit(all)
    }

    /// Cuts a list down to maxEntries, oldest first. With a filter set, the
    /// oldest non-matching entries go first; matching ones go only when
    /// matches alone are over the limit.
    private func trimToLimit(_ list: [Entry]) -> [Entry] {
        let excess = list.count - maxEntries
        guard excess > 0 else { return list }
        let query = filterQuery
        guard !query.isEmpty else { return Array(list.dropFirst(excess)) }

        let matches = list.map { $0.searchableRaw.contains(query) }
        let nonMatching = matches.lazy.filter { !$0 }.count
        var dropOther = min(excess, nonMatching)
        var dropMatching = excess - dropOther
        var kept: [Entry] = []
        kept.reserveCapacity(maxEntries)
        for (entry, isMatch) in zip(list, matches) {
            if isMatch {
                if dropMatching > 0 { dropMatching -= 1; continue }
            } else if dropOther > 0 {
                dropOther -= 1
                continue
            }
            kept.append(entry)
        }
        return kept
    }

    private func prettify(line: String) -> String {
        if let range = line.range(of: ": ") {
            let messagePart = line[range.upperBound...]
            return String(messagePart)
        }
        return line
    }

    private func scheduleFlushIfNeeded() {
        guard !isPaused else { return }
        guard !pendingEntries.isEmpty else { return }
        guard flushTimer == nil else { return }
        guard updateInterval > 0 else {
            // Live mode uses batchTimer instead
            return
        }

        flushTimer = Timer.scheduledTimer(withTimeInterval: updateInterval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.flushTimer = nil
                guard !self.isPaused else { return }
                self.flushAllPending()
                if !self.pendingEntries.isEmpty {
                    self.scheduleFlushIfNeeded()
                }
            }
        }

        if let flushTimer {
            RunLoop.main.add(flushTimer, forMode: .common)
        }
    }

    private func scheduleAutoRetry() {
        guard !isStreaming else { return }
        guard retryTimer == nil else { return }
        let timer = Timer(timeInterval: 2.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.retryTimer = nil
                if !self.isStreaming && !self.isPaused {
                    self.start()
                }
            }
        }
        retryTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }
}
