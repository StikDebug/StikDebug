//
//  ScriptStore.swift
//  StikDebug
//

import Foundation
import StikCore

struct ScriptResource {
    let resourceName: String
    let fileName: String
}

enum ScriptStore {
    static let directoryName = "scripts"
    static let assignmentKey = UserDefaults.Keys.bundleScriptMap
    static let favoriteAppNamesSuiteName = "group.com.stik.sj"
    static let favoriteAppNamesKey = "favoriteAppNames"
    static let defaultScriptName = UserDefaults.Keys.defaultScriptNameValue
    static let bundledResources: [ScriptResource] = [
        ScriptResource(resourceName: "maciOS", fileName: "maciOS.js"),
        ScriptResource(resourceName: "universal", fileName: "universal.js"),
        ScriptResource(resourceName: "Geode", fileName: "Geode.js"),
        ScriptResource(resourceName: "legacy", fileName: "legacy.js")
    ]

    static var directoryURL: URL {
        URL.documentsDirectory.appendingPathComponent(directoryName)
    }

    static func isBuiltInScript(_ url: URL) -> Bool {
        bundledResources.contains { $0.fileName == url.lastPathComponent }
    }

    static func importScript(from source: URL, fileManager: FileManager = .default) throws -> URL {
        guard let fileName = normalizedScriptFileName(source.lastPathComponent) else {
            throw CocoaError(.fileReadInvalidFileName)
        }

        let directory = try prepareDirectory(fileManager: fileManager)
        let name = fileName as NSString
        var destination = directory.appendingPathComponent(fileName)
        var copyNumber = 2
        while true {
            do {
                try fileManager.copyItem(at: source, to: destination)
                return destination
            } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                error.code == CocoaError.fileWriteFileExists.rawValue {
                destination = directory.appendingPathComponent("\(name.deletingPathExtension) (\(copyNumber)).\(name.pathExtension)")
                copyNumber += 1
            }
        }
    }

    @discardableResult
    static func prepareDirectory(fileManager: FileManager = .default) throws -> URL {
        let directory = directoryURL
        var isDirectory: ObjCBool = false
        let exists = fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory)

        if exists && !isDirectory.boolValue {
            try fileManager.removeItem(at: directory)
        }

        if !exists || !isDirectory.boolValue {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        try ensureBundledScripts(in: directory, fileManager: fileManager)
        return directory
    }

    static func scriptURL(named scriptName: String, fileManager: FileManager = .default) throws -> URL {
        guard let scriptName = normalizedScriptFileName(scriptName) else {
            throw CocoaError(.fileReadInvalidFileName)
        }

        let directory = try prepareDirectory(fileManager: fileManager)
        return directory.appendingPathComponent(scriptName)
    }

    static func script(named scriptName: String, fileManager: FileManager = .default) -> (data: Data, name: String)? {
        guard let normalizedName = normalizedScriptFileName(scriptName),
              let scriptURL = try? scriptURL(named: normalizedName, fileManager: fileManager),
              let data = try? Data(contentsOf: scriptURL) else {
            return nil
        }

        return (data, normalizedName)
    }

    static func assignedScriptName(for bundleID: String, defaults: UserDefaults = .standard) -> String? {
        assignedScriptMap(defaults: defaults)[bundleID]
    }

    static func updateAssignedScriptName(_ scriptName: String?, for bundleID: String, defaults: UserDefaults = .standard) {
        var mapping = assignedScriptMap(defaults: defaults)
        if let scriptName, let normalizedName = normalizedScriptFileName(scriptName) {
            mapping[bundleID] = normalizedName
        } else {
            mapping.removeValue(forKey: bundleID)
        }
        defaults.set(mapping, forKey: assignmentKey)
    }

    static func preferredScript(for bundleID: String, fileManager: FileManager = .default) -> (data: Data, name: String)? {
        assignedScript(for: bundleID, fileManager: fileManager) ?? autoScript(for: bundleID, fileManager: fileManager)
    }

    static func favoriteAppName(
        for bundleID: String,
        defaults: UserDefaults? = UserDefaults(suiteName: favoriteAppNamesSuiteName)
    ) -> String? {
        let names = defaults?.dictionary(forKey: favoriteAppNamesKey) as? [String: String]
        return names?[bundleID]
    }

    static func normalizedScriptFileName(_ candidate: String) -> String? {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("/"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0") else {
            return nil
        }

        let fileName = URL(fileURLWithPath: trimmed).lastPathComponent
        guard fileName == trimmed,
              fileName != ".",
              fileName != "..",
              URL(fileURLWithPath: fileName).pathExtension.lowercased() == "js" else {
            return nil
        }

        return fileName
    }

    private static func bundledURL(for resource: ScriptResource) -> URL? {
        Debugger.scriptURL(named: resource.resourceName)
            ?? Bundle.main.url(forResource: resource.resourceName, withExtension: "js")
    }

    private static func ensureBundledScripts(in directory: URL, fileManager: FileManager) throws {
        for resource in bundledResources {
            guard let bundleURL = bundledURL(for: resource) else {
                continue
            }

            let destination = directory.appendingPathComponent(resource.fileName)
            if !fileManager.fileExists(atPath: destination.path) {
                if resource.resourceName == "universal" {
                    let source = try String(contentsOf: bundleURL, encoding: .utf8)
                    try source.replacingOccurrences(of: "let logLevel = LOG_INFO;", with: "let logLevel = LOG_VERBOSE;")
                        .write(to: destination, atomically: true, encoding: .utf8)
                } else {
                    try fileManager.copyItem(at: bundleURL, to: destination)
                }
            }
        }
    }

    private static func assignedScript(for bundleID: String, fileManager: FileManager) -> (data: Data, name: String)? {
        guard let scriptName = assignedScriptName(for: bundleID),
              let scriptURL = try? scriptURL(named: scriptName, fileManager: fileManager),
              let data = try? Data(contentsOf: scriptURL) else {
            return nil
        }

        return (data, scriptName)
    }

    private static func autoScript(for bundleID: String, fileManager: FileManager) -> (data: Data, name: String)? {
        guard ProcessInfo.processInfo.hasTXM else {
            return nil
        }
        guard #available(iOS 26, *) else {
            return nil
        }

        let appName = (try? JITEnableContext.shared.getAppList()[bundleID]) ?? favoriteAppName(for: bundleID)
        guard let appName,
              let resource = autoScriptResource(for: appName) else {
            return nil
        }

        if let scriptURL = try? scriptURL(named: resource.fileName, fileManager: fileManager),
           let data = try? Data(contentsOf: scriptURL) {
            return (data, resource.fileName)
        }

        guard let bundleURL = bundledURL(for: resource),
              let data = try? Data(contentsOf: bundleURL) else {
            return nil
        }

        return (data, resource.fileName)
    }

    private static func assignedScriptMap(defaults: UserDefaults) -> [String: String] {
        let rawMap = defaults.dictionary(forKey: assignmentKey) as? [String: String] ?? [:]
        return rawMap.compactMapValues(normalizedScriptFileName)
    }
}
