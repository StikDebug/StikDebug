//
//  DebugKeepAliveLease.swift
//  StikDebug
//

import Foundation
import UIKit

final class DebugKeepAliveLease {
    private static var activeScripts: [ObjectIdentifier: DebugKeepAliveLease] = [:]

    private var isKeepingAlive = false
    private var usesLiveActivityAudio = false
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var activity: KeepAliveLiveActivity.Session?
    private var activityEnd: Task<Void, Never>?
    private var scriptCompletion: KeepAliveLiveActivity.Work?
    private var scriptOutput: String?
    private weak var scriptModel: RunJSViewModel?
    private var stopRequested = false

    init() {
        activate()
    }

    @discardableResult
    func invalidate(jitCompleted: Bool = false) -> Task<Void, Never>? {
        runOnMain {
            self.stopKeepAliveWorkers()
            self.unregisterScript()
            let completion = jitCompleted ? self.scriptCompletion ?? .jitComplete : nil
            if let end = KeepAliveLiveActivity.end(self.activity, completion: completion, detail: self.scriptOutput) {
                self.activity = nil
                self.activityEnd = end
                Task { @MainActor in
                    await end.value
                    self.endBackgroundTask()
                    self.stopLiveActivityAudio()
                }
            } else if self.activityEnd == nil {
                self.endBackgroundTask()
                self.stopLiveActivityAudio()
            }
            return self.activityEnd
        }
    }

    func scriptDidStart(_ model: RunJSViewModel) {
        runOnMain {
            self.scriptModel = model
            if self.activity == nil, UIApplication.shared.applicationState == .active {
                self.activity = KeepAliveLiveActivity.start(.script)
            } else {
                KeepAliveLiveActivity.update(self.activity, work: .script)
            }
            if self.activity != nil {
                Self.activeScripts[ObjectIdentifier(self)] = self
            }
        }
    }

    @MainActor
    static func stopScript(activityID: String) {
        guard let lease = activeScripts.values.first(where: { $0.activity?.id == activityID }),
              let model = lease.scriptModel,
              !lease.stopRequested else { return }
        lease.stopRequested = true
        model.requestStop()
        KeepAliveLiveActivity.update(lease.activity, work: .stoppingScript)
    }

    func scriptDidLog(_ detail: String) {
        runOnMain {
            guard !self.stopRequested else { return }
            KeepAliveLiveActivity.update(self.activity, work: .script, detail: detail)
        }
    }

    func scriptDidFinish(succeeded: Bool, output: String?) {
        runOnMain {
            self.stopKeepAliveWorkers()
            self.unregisterScript()
            self.scriptCompletion = self.stopRequested ? .scriptStopped : (succeeded ? .scriptFinished : .scriptFailed)
            self.scriptOutput = output
            KeepAliveLiveActivity.update(self.activity, work: .finishingJIT, detail: output)
        }
    }

    private func unregisterScript() {
        Self.activeScripts.removeValue(forKey: ObjectIdentifier(self))
        scriptModel = nil
    }

    private func stopKeepAliveWorkers() {
        guard isKeepingAlive else { return }
        isKeepingAlive = false
        BackgroundAudioManager.shared.requestStop()
        BackgroundLocationManager.shared.requestStop()
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    private func stopLiveActivityAudio() {
        guard usesLiveActivityAudio else { return }
        usesLiveActivityAudio = false
        BackgroundAudioManager.shared.releaseLiveActivityDebugAudio()
    }

    private func activate() {
        runOnMain {
            self.isKeepingAlive = true
            self.usesLiveActivityAudio = KeepAliveMethod.current == .liveActivities
            if self.usesLiveActivityAudio {
                BackgroundAudioManager.shared.requestLiveActivityDebugAudio()
            }
            BackgroundAudioManager.shared.requestStart()
            BackgroundLocationManager.shared.requestStart()
            self.backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "StikDebugDebugSession") { [weak self] in
                LogManager.shared.addWarningLog("Debug session background task expired")
                self?.endBackgroundTask()
            }
            self.activity = KeepAliveLiveActivity.start(.jit)
        }
    }

    private func runOnMain<T>(_ work: () -> T) -> T {
        if Thread.isMainThread {
            return work()
        } else {
            return DispatchQueue.main.sync(execute: work)
        }
    }
}
