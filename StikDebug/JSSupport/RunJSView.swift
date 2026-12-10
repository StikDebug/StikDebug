//
//  RunJSView.swift
//  StikDebug
//
//  Created by s s on 2025/4/24.
//

import SwiftUI
import JavaScriptCore
import idevice

typealias RemoteServerHandle = OpaquePointer
typealias ScreenshotClientHandle = OpaquePointer

final class RunJSViewModel: ObservableObject, Identifiable, @unchecked Sendable {
    let id = UUID()
    var context: JSContext?
    @Published var logs: [String] = []
    @Published var scriptName: String = "Script"
    private let interruptionLock = NSLock()
    private var executionInterrupted = false
    private(set) var activityOutput: String?
    private(set) var didConfirmDetach = false
    private(set) var attachUnconfirmed = false
    var pid: Int
    var debugProxy: OpaquePointer?
    var remoteServer: OpaquePointer?
    var semaphore: DispatchSemaphore?
    let resumeBundleID: String?

    private let resumeLock = NSLock()
    private var hasResumedApp = false

    init(pid: Int, debugProxy: OpaquePointer?, remoteServer: OpaquePointer?, semaphore: DispatchSemaphore?, resumeBundleID: String? = nil) {
        self.pid = pid
        self.debugProxy = debugProxy
        self.remoteServer = remoteServer
        self.semaphore = semaphore
        self.resumeBundleID = resumeBundleID
    }
    
    func runScript(path: URL, scriptName: String? = nil) throws {
        try runScript(data: Data(contentsOf: path), name: scriptName)
    }
    
    func requestStop() {
        interruptionLock.withLock {
            executionInterrupted = true
        }
    }

    private func checkForInterruption() -> Bool {
        guard interruptionLock.withLock({ executionInterrupted }) else { return false }
        raiseException("Script execution is interrupted by StikDebug.")
        return true
    }

    @discardableResult
    func runScript(data: Data, name: String? = nil, onOutput: ((String) -> Void)? = nil) throws -> Bool {
        activityOutput = nil
        didConfirmDetach = false
        attachUnconfirmed = false
        let displayName = name ?? "Script"
        DispatchQueue.main.async {
            self.scriptName = displayName
        }

        _ = resumeTargetApp()

        guard let scriptContent = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        
        let getPidFunction: @convention(block) () -> Int = {
            guard !self.checkForInterruption() else { return 0 }
            return self.pid
        }
        
        let sendCommandFunction: @convention(block) (String?) -> String? = { commandStr in
            guard let commandStr else {
                self.context?.exception = JSValue(object: "Command should not be nil.", in: self.context!)
                return ""
            }
            guard !self.checkForInterruption() else { return "" }

            let response = handleJSContextSendDebugCommand(self.context, commandStr, self.debugProxy) ?? ""
            if commandStr.hasPrefix("vAttach;") {
                self.didConfirmDetach = false
                self.attachUnconfirmed = !JITEnableContext.isConfirmedDebugAttach(response)
                if self.attachUnconfirmed {
                    self.raiseException(DebugSessionFailure.attach.localizedDescription)
                }
            } else if commandStr == "D", response == "OK" {
                self.didConfirmDetach = true
            }
            return response
        }
        
        var lastActivityUpdate: ContinuousClock.Instant?
        let logFunction: @convention(block) (String) -> Void = { logStr in
            guard !self.checkForInterruption() else { return }
            if let onOutput, let preview = Self.activityPreview(logStr) {
                self.activityOutput = preview
                let now = ContinuousClock.now
                if lastActivityUpdate.map({ $0.duration(to: now) >= .seconds(2) }) ?? true {
                    lastActivityUpdate = now
                    onOutput(preview)
                }
            }
            DispatchQueue.main.async {
                self.logs.append(logStr)
            }
        }
        
        let prepareMemoryRegionFunction: @convention(block) (UInt64, UInt64) -> String = { startAddr, regionSize in
            guard !self.checkForInterruption() else { return "" }
            return handleJITPageWrite(self.context, startAddr, regionSize, self.debugProxy) ?? ""
        }
        
        let takeScreenshotFunction: @convention(block) (String?) -> String? = { fileName in
            return self.captureScreenshot(named: fileName)
        }
        
        let hasTXMFunction: @convention(block) () -> Bool = {
            guard !self.checkForInterruption() else { return false }
            return ProcessInfo.processInfo.hasTXM
        }

        let resumeAppFunction: @convention(block) () -> String = {
            guard !self.checkForInterruption() else { return "" }
            return self.resumeTargetApp()
        }

        context = JSContext()
        context?.setObject(resumeAppFunction, forKeyedSubscript: "resume_app" as NSString)
        context?.setObject(hasTXMFunction, forKeyedSubscript: "hasTXM" as NSString)
        context?.setObject(getPidFunction, forKeyedSubscript: "get_pid" as NSString)
        context?.setObject(sendCommandFunction, forKeyedSubscript: "send_command" as NSString)
        context?.setObject(prepareMemoryRegionFunction, forKeyedSubscript: "prepare_memory_region" as NSString)
        context?.setObject(takeScreenshotFunction, forKeyedSubscript: "take_screenshot" as NSString)
        context?.setObject(logFunction, forKeyedSubscript: "log" as NSString)
        
        let result = checkForInterruption() ? nil : context?.evaluateScript(scriptContent)
        let exception = context?.exception?.debugDescription
        let succeeded = context != nil && exception == nil
        if onOutput != nil, succeeded, let result,
           result.isString || result.isNumber || result.isBoolean,
           let value = result.toString(), let preview = Self.activityPreview(value) {
            activityOutput = preview
        }
        if let semaphore {
            semaphore.signal()
        }

        DispatchQueue.main.async {
            if let exception {
                self.logs.append(exception)
            }
            self.logs.append("Script Execution Completed")
            self.logs.append("You are safe to close this window.")
        }
        return succeeded
    }

    private static func activityPreview(_ text: String) -> String? {
        let preview = String(text.unicodeScalars.prefix(160))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return preview.isEmpty ? nil : preview
    }
    
    @discardableResult
    private func resumeTargetApp() -> String {
        resumeLock.lock()
        if hasResumedApp {
            resumeLock.unlock()
            return "OK"
        }
        guard let resumeBundleID else {
            resumeLock.unlock()
            return "no app to return to for this session"
        }
        hasResumedApp = true
        resumeLock.unlock()

        appendLog("Returning to \(resumeBundleID)...")
        let success: Bool
        if let remoteServer {
            success = JITEnableContext.shared.relaunchApp(resumeBundleID, usingRemoteServer: remoteServer)
        } else {
            success = JITEnableContext.shared.relaunchApp(resumeBundleID)
        }
        guard success else {
            appendLog("Failed to return to \(resumeBundleID) — continuing in the foreground.")
            return "failed to return to \(resumeBundleID)"
        }
        return "OK"
    }

    private func appendLog(_ message: String) {
        DispatchQueue.main.async {
            self.logs.append(message)
        }
    }

    private func captureScreenshot(named preferredName: String?) -> String {
        guard !checkForInterruption() else { return "" }
        guard let remoteServer else {
            raiseException("Screenshot capture is unavailable in the current session.")
            return ""
        }
        
        var screenshotClient: ScreenshotClientHandle?
        let creationError = screenshot_client_new(remoteServer, &screenshotClient)
        if let creationError {
            let message = describeIdeviceError(creationError)
            idevice_error_free(creationError)
            raiseException("Failed to create screenshot client: \(message)")
            return ""
        }
        guard let screenshotClient else {
            raiseException("Failed to allocate screenshot client.")
            return ""
        }
        defer { screenshot_client_free(screenshotClient) }
        
        var buffer: UnsafeMutablePointer<UInt8>?
        var length: UInt = 0
        let captureError = screenshot_client_take_screenshot(screenshotClient, &buffer, &length)
        if let captureError {
            let message = describeIdeviceError(captureError)
            idevice_error_free(captureError)
            raiseException("Failed to take screenshot: \(message)")
            return ""
        }
        guard let buffer else {
            raiseException("Device returned empty screenshot data.")
            return ""
        }
        defer { idevice_data_free(buffer, length) }
        
        let data = Data(bytes: buffer, count: Int(length))
        do {
            let fileURL = try screenshotFileURL(preferredName: preferredName)
            try data.write(to: fileURL, options: .atomic)
            return fileURL.path
        } catch {
            raiseException("Failed to save screenshot: \(error.localizedDescription)")
            return ""
        }
    }
    
    private func screenshotFileURL(preferredName: String?) throws -> URL {
        let directory = URL.documentsDirectory.appendingPathComponent("screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileManager = FileManager.default
        let initialName = sanitizedScreenshotName(from: preferredName)
        var targetURL = directory.appendingPathComponent(initialName)
        guard fileManager.fileExists(atPath: targetURL.path) else {
            return targetURL
        }
        
        let baseName = targetURL.deletingPathExtension().lastPathComponent
        let ext = targetURL.pathExtension.isEmpty ? "png" : targetURL.pathExtension
        var counter = 1
        repeat {
            let candidate = "\(baseName)-\(counter).\(ext)"
            targetURL = directory.appendingPathComponent(candidate)
            counter += 1
        } while fileManager.fileExists(atPath: targetURL.path)
        return targetURL
    }
    
    private func sanitizedScreenshotName(from preferredName: String?) -> String {
        let defaultName = "screenshot-\(Int(Date().timeIntervalSince1970))"
        guard let candidate = preferredName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !candidate.isEmpty else {
            return "\(defaultName).png"
        }
        
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        var sanitized = ""
        sanitized.reserveCapacity(candidate.count)
        for scalar in candidate.unicodeScalars {
            if allowed.contains(scalar) {
                sanitized.append(Character(scalar))
            } else {
                sanitized.append("_")
            }
        }
        if sanitized.isEmpty {
            sanitized = defaultName
        }
        if !sanitized.lowercased().hasSuffix(".png") {
            sanitized += ".png"
        }
        return sanitized
    }
    
    private func describeIdeviceError(_ error: UnsafeMutablePointer<IdeviceFfiError>) -> String {
        if let messagePointer = error.pointee.message {
            return "[\(error.pointee.code)] \(String(cString: messagePointer))"
        }
        return "[\(error.pointee.code)] Unknown error"
    }
    
    private func raiseException(_ message: String) {
        guard let context else { return }
        context.exception = JSValue(object: message, in: context)
    }
}

struct RunJSView: View {
    @ObservedObject var model: RunJSViewModel

    var body: some View {
        ScrollViewReader { proxy in
            List {
                if model.logs.isEmpty {
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Starting script...")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(Array(model.logs.enumerated()), id: \.offset) { index, logStr in
                        Text(logStr)
                            .id(index)
                    }
                }
            }
            .navigationTitle("Running \(model.scriptName)")
            .onChange(of: model.logs.count) { _, newCount in
                guard newCount > 0 else { return }
                withAnimation {
                    proxy.scrollTo(newCount - 1, anchor: .bottom)
                }
            }
        }
    }
}
