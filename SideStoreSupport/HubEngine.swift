//
//  HubEngine.swift
//  SideStoreSupport — akimbohh hub
//
//  Hub-side end of the buried SideStore: starts the headless built-in SideStore in LiveProcess
//  (RefreshHandler) and sends it JSON commands (HubBridge in the akimbohh/SideStore fork).
//  LiveContainerSwiftUI reaches this class by name (no link dependency): HubEngine.shared.
//

import Foundation

@objc(HubEngine)
public final class HubEngine: NSObject, @unchecked Sendable {
    @objc public static let shared = HubEngine()

    /// Hub never shows SideStore's own UI or notifications.
    static let hubMode = true

    /// JSON events (log lines, 2FA prompts) for the Hub UI. Delivered on the main queue.
    @objc public var onEvent: ((String) -> Void)? {
        didSet {
            RefreshHandler.shared.onHubEvent = { [weak self] json in
                DispatchQueue.main.async { self?.onEvent?(json) }
            }
        }
    }

    /// Set by the Hub UI (AkimboEngine): runs a full refresh and replies with its JSON result.
    /// Used by the "Refresh Hub" App Intent so Shortcuts automations go through the same path.
    @objc public var refreshAction: ((@escaping (String) -> Void) -> Void)?

    private let queue = DispatchQueue(label: "hub.engine")
    private var chain: Task<Void, Never>? = nil

    /// Runs one HubBridge command (serialised, except twoFactor which must reach a waiting sign-in).
    @objc(call:args:reply:)
    public func call(_ command: String, args: String, reply: @escaping (String) -> Void) {
        let run: @Sendable () async -> Void = {
            let result = await self.send(command, args: args)
            DispatchQueue.main.async { reply(result) }
        }
        if command == "twoFactor" || command == "log" {
            Task { await run() }
            return
        }
        queue.sync {
            let previous = chain
            chain = Task {
                await previous?.value
                await run()
            }
        }
    }

    private func event(_ stage: String, _ message: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        let line = "\(f.string(from: Date())) [hub][\(stage)] \(message)"
        NSLog("%@", line)
        let json = Self.json(["event": "log", "line": line])
        DispatchQueue.main.async { self.onEvent?(json) }
    }

    private func send(_ command: String, args: String) async -> String {
        let handler = RefreshHandler.shared
        do {
            if handler.connection == nil || handler.sideStorePid <= 0 || getpgid(handler.sideStorePid) <= 0 {
                event("launch", "starting the built-in signer (headless SideStore in LiveProcess)…")
            }
            try await handler.ensureSideStoreRunning()
        } catch {
            event("launch", "FAILED: \(error.localizedDescription)")
            return Self.json(["ok": false, "stage": "launch", "error": error.localizedDescription])
        }
        guard let connection = handler.connection else {
            event("launch", "FAILED: no XPC connection from the signer")
            return Self.json(["ok": false, "stage": "launch", "error": "The built-in signer started but didn't connect. Is the LiveProcess extension installed?"])
        }
        return await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
            let once = Once()
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                once.run { c.resume(returning: Self.json(["ok": false, "stage": "launch",
                                                         "error": "Lost the built-in signer: \(error.localizedDescription)"])) }
            } as? RefreshClient
            guard let proxy else {
                once.run { c.resume(returning: Self.json(["ok": false, "stage": "launch", "error": "XPC proxy unavailable"])) }
                return
            }
            proxy.hubCommand(command, args: args) { json in
                once.run { c.resume(returning: json ?? "{\"ok\":false,\"stage\":\"launch\",\"error\":\"empty reply\"}") }
            }
        }
    }

    static func json(_ obj: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func run(_ body: () -> Void) {
        lock.lock()
        if done { lock.unlock(); return }
        done = true
        lock.unlock()
        body()
    }
}
