//
//  JSDebugSupport.swift
//  StikDebug
//
//  Created by Stephen on 2026/3/30.
//

import Foundation
import JavaScriptCore
import StikCore

private func jsException(_ message: String, in context: JSContext?) {
    guard let context else { return }
    context.exception = JSValue(object: message, in: context)
}

func handleJSContextSendDebugCommand(_ context: JSContext?, _ commandStr: String, _ debugProxy: OpaquePointer?) -> String? {
    guard let debugProxy else {
        jsException("debug proxy is unavailable", in: context)
        return nil
    }

    do {
        return try Debugger.sendCommand(commandStr, over: debugProxy)
    } catch {
        jsException(error.localizedDescription, in: context)
        return nil
    }
}

func handleJITPageWrite(_ context: JSContext?, _ startAddr: UInt64, _ jitPagesSize: UInt64, _ debugProxy: OpaquePointer?) -> String? {
    guard let debugProxy else {
        jsException("debug proxy is unavailable", in: context)
        return nil
    }

    do {
        try Debugger.prepareMemoryRegion(startAddr, length: jitPagesSize, over: debugProxy)
        return "OK"
    } catch {
        jsException(error.localizedDescription, in: context)
        return nil
    }
}
