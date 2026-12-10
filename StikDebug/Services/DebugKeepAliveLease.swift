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
    private var scriptName: String?
    private weak var scriptModel: RunJSViewModel?
    private var stopRequested = false

    init(usesBackgroundRuntime: Bool = true) {
        if usesBackgroundRuntime { activate() }
    }

    func complete(error: Error? = nil) -> (KeepAliveLiveActivity.Work, Task<Void, Never>?) {
        runOnMain {
            let outcome: KeepAliveLiveActivity.Work
            if self.scriptCompletion == .attachFailed || (error as? DebugSessionFailure) == .attach {
                outcome = .attachFailed
            } else if (error as? DebugSessionFailure) == .detach {
                outcome = .detachFailed
            } else if error != nil {
                outcome = .jitFailed
            } else {
                outcome = self.scriptCompletion ?? .jitComplete
            }
            return (outcome, self.invalidate(completion: outcome))
        }
    }

    @discardableResult
    func invalidate(completion: KeepAliveLiveActivity.Work? = nil) -> Task<Void, Never>? {
        runOnMain {
            self.stopKeepAliveWorkers()
            self.unregisterScript()
            let detail = self.scriptOutput ?? self.scriptName
            if let end = KeepAliveLiveActivity.end(self.activity, completion: completion, detail: detail) {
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

    func scriptDidStart(_ model: RunJSViewModel, name: String) {
        runOnMain {
            self.scriptModel = model
            self.scriptName = String(name.unicodeScalars.prefix(160))
            if self.activity == nil, UIApplication.shared.applicationState == .active {
                self.activity = KeepAliveLiveActivity.start(.script, detail: self.scriptName)
            } else {
                KeepAliveLiveActivity.update(self.activity, work: .script, detail: self.scriptName)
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
        KeepAliveLiveActivity.update(lease.activity, work: .stoppingScript, detail: lease.scriptName)
    }

    func scriptDidLog(_ detail: String) {
        runOnMain {
            guard !self.stopRequested else { return }
            KeepAliveLiveActivity.update(self.activity, work: .script, detail: detail)
        }
    }

    func scriptDidFinish(succeeded: Bool, output: String?, attachUnconfirmed: Bool) {
        runOnMain {
            self.stopKeepAliveWorkers()
            self.unregisterScript()
            if self.stopRequested {
                self.scriptCompletion = .scriptStopped
            } else if attachUnconfirmed {
                self.scriptCompletion = .attachFailed
            } else {
                self.scriptCompletion = succeeded ? .scriptFinished : .scriptFailed
            }
            self.scriptOutput = output
            KeepAliveLiveActivity.update(self.activity, work: .finishingJIT, detail: output ?? self.scriptName)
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
