//
//  AkimboEngine.swift
//  Modified by akimbohh for a private hub.
//
//  Hub's own signing + 7-day refresh, using the buried SideStore (HubEngine in SideStoreSupport →
//  HubBridge in the akimbohh/SideStore fork). Apple ID sign-in uses only our anisette server and
//  installs go through the sidestore-reflector on Tailscale. Every step is logged by stage:
//  launch, setup, anisette, apple, 2fa, certificate, reflector, refresh, profile, sign, install.
//

import Foundation
import SwiftUI
import UserNotifications
import BackgroundTasks
import Security

@MainActor
final class AkimboEngine: ObservableObject {
    static let shared = AkimboEngine()

    static let bgTaskID = "com.kdt.livecontainer.bgtask.hubrefresh"
    static let defaultDeviceIP = "100.65.65.26"
    private static let lastRefreshKey = "AkimboLastRefreshOK"
    private static let lastResultKey = "AkimboLastRefreshResult"

    struct TwoFactorPrompt: Equatable {
        var kind: String          // trustedDevice | sms | voice
        var error: String
        var phones: [String]
    }

    @Published private(set) var status: [String: Any] = [:]
    @Published private(set) var log: [String] = []
    @Published private(set) var busy: String?
    @Published var twoFactor: TwoFactorPrompt?
    @Published var lastError: String?
    @Published private(set) var lastResult: String?

    @AppStorage("AkimboDeviceIP", store: LCUtils.appGroupUserDefault) var deviceIP = AkimboEngine.defaultDeviceIP

    /// The embedded signer exists (LiveContainer+SideStore build with our SideStore).
    var available: Bool { UserDefaults.sideStoreExist() && NSClassFromString("HubEngine") != nil }

    var signedIn: Bool { status["signedIn"] as? Bool ?? false }
    var appleID: String { status["appleID"] as? String ?? "" }
    var team: String { status["team"] as? String ?? "" }
    var certExpiry: Date? { (status["certExpiry"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) } }
    var pairingFile: Bool { status["pairingFile"] as? Bool ?? false }
    var apps: [[String: Any]] { status["apps"] as? [[String: Any]] ?? [] }
    var activeApps: Int { status["activeApps"] as? Int ?? apps.count }
    var activeAppsLimit: Int { status["activeAppsLimit"] as? Int ?? 3 }
    var appIDsThisWeek: Int { status["appIDsThisWeek"] as? Int ?? 0 }
    var lastRefreshOK: Date? { UserDefaults.standard.object(forKey: Self.lastRefreshKey) as? Date }

    /// Days left on Hub's own install (its embedded profile), the thing that must never lapse.
    var hubDaysLeft: Int? {
        if AkimboConfig.isDemo { return 6 }
        return AkimboFeed.hubSignatureExpiry().map { Int(floor($0.timeIntervalSinceNow / 86400)) }
    }

    private init() {
        lastResult = UserDefaults.standard.string(forKey: Self.lastResultKey)
        if AkimboConfig.isDemo {
            status = ["signedIn": false, "pairingFile": true, "activeApps": 1, "activeAppsLimit": 3, "appIDsThisWeek": 2]
            if UserDefaults.standard.bool(forKey: "AkimboDemo2FA") {   // CI screenshot of the code sheet
                twoFactor = TwoFactorPrompt(kind: "trustedDevice", error: "", phones: ["•••• ••• •• 42"])
            }
        }
    }

    // MARK: wiring (called once at launch from AppDelegate)

    func install() {
        guard available, let engine = Self.engineObject() else { return }
        let onEvent: @convention(block) (NSString) -> Void = { json in
            Task { @MainActor in AkimboEngine.shared.handleEvent(json as String) }
        }
        engine.setValue(onEvent, forKey: "onEvent")
        let refreshAction: @convention(block) (@escaping @convention(block) (NSString) -> Void) -> Void = { done in
            Task { @MainActor in
                let r = await AkimboEngine.shared.refresh(reason: "Shortcut")
                done(Self.json(r) as NSString)
            }
        }
        engine.setValue(refreshAction, forKey: "refreshAction")
        registerBackgroundTask()
    }

    private static func engineObject() -> NSObject? {
        guard let cls = NSClassFromString("HubEngine") as? NSObject.Type else { return nil }
        return cls.value(forKey: "shared") as? NSObject
    }

    // MARK: commands

    @discardableResult
    func call(_ command: String, _ args: [String: Any] = [:]) async -> [String: Any] {
        guard available, let engine = Self.engineObject() else {
            return ["ok": false, "stage": "launch", "error": "This Hub build has no built-in signer (install the Hub+signer IPA)."]
        }
        var a = args
        a["deviceIP"] = deviceIP.trimmingCharacters(in: .whitespaces).isEmpty ? Self.defaultDeviceIP : deviceIP
        let argJSON = Self.json(a)
        let sel = NSSelectorFromString("call:args:reply:")
        guard let method = class_getInstanceMethod(type(of: engine), sel) else {
            return ["ok": false, "stage": "launch", "error": "HubEngine.call missing"]
        }
        typealias Fn = @convention(c) (NSObject, Selector, NSString, NSString, @escaping @convention(block) (NSString) -> Void) -> Void
        let fn = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        let reply: String = await withCheckedContinuation { c in
            fn(engine, sel, command as NSString, argJSON as NSString) { json in c.resume(returning: json as String) }
        }
        var out = (try? JSONSerialization.jsonObject(with: Data(reply.utf8))) as? [String: Any] ?? ["ok": false, "error": reply]
        if let lines = out.removeValue(forKey: "log") as? [String] { mergeLog(lines) }
        if out["signedIn"] != nil { status = out }
        return out
    }

    func refreshStatus() async {
        guard available else { return }
        await call("status")
    }

    func signIn(email: String, password: String) async {
        busy = "Signing in…"; lastError = nil
        defer { busy = nil; twoFactor = nil }
        let r = await call("signIn", ["email": email, "password": password])
        if r["ok"] as? Bool != true {
            lastError = Self.message(r)
        } else {
            importSigningCertificate()
        }
    }

    func submitCode(_ code: String) async {
        twoFactor = nil
        await call("twoFactor", ["code": code])
    }

    func textMeInstead() async {
        twoFactor = nil
        await call("twoFactor", ["code": "sms"])
    }

    func signOut() async {
        busy = "Signing out…"; defer { busy = nil }
        let r = await call("signOut")
        if r["ok"] as? Bool != true { lastError = Self.message(r) }
    }

    func importPairing(from url: URL) async {
        busy = "Importing pairing file…"; lastError = nil
        defer { busy = nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else {
            lastError = "Couldn't read that file as a pairing file."
            return
        }
        let r = await call("importPairing", ["contents": contents])
        if r["ok"] as? Bool != true { lastError = Self.message(r) }
    }

    /// iloader (on dru) can place the pairing file in Hub's Documents; hand it to the signer once.
    func importPlacedPairingFileIfAny() async {
        guard available, !pairingFile else { return }
        let docs = LCPath.docPath
        let names = (try? FileManager.default.contentsOfDirectory(atPath: docs.path)) ?? []
        guard let name = names.first(where: { $0.hasSuffix(".mobiledevicepairing") || $0.hasPrefix("PairingFile") || $0 == "pairingFile.plist" }) else { return }
        appendLog("pairing", "found \(name) placed by iloader; importing")
        await importPairing(from: docs.appendingPathComponent(name))
    }

    /// Standalone install of a feed IPA through the signer + reflector (uses an app slot + App ID).
    func installStandalone(_ url: URL) async -> String? {
        busy = "Installing…"; lastError = nil
        defer { busy = nil }
        let r = await call("install", ["url": url.absoluteString])
        if r["ok"] as? Bool != true {
            let m = Self.message(r)
            lastError = m
            notify(id: "hub-install-failed", title: "Standalone install failed", body: m)
            return m
        }
        return nil
    }

    // MARK: refresh (7-day): Hub itself + standalone apps

    @discardableResult
    func refresh(reason: String) async -> [String: Any] {
        guard available else { return ["ok": false, "stage": "launch", "error": "no built-in signer"] }
        if busy != nil, busy?.hasPrefix("Refreshing") == true { return ["ok": false, "error": "already refreshing"] }
        busy = "Refreshing…"; lastError = nil
        defer { busy = nil }
        appendLog("refresh", "refresh started (\(reason))")
        let r = await call("refresh")
        let ok = r["ok"] as? Bool == true
        if ok {
            UserDefaults.standard.set(Date(), forKey: Self.lastRefreshKey)
            importSigningCertificate()
            lastResult = "Refreshed \(r["refreshed"] as? Int ?? 0) app(s) · \(Self.short(Date()))"
            appendLog("refresh", "done")
        } else {
            let m = Self.message(r)
            lastError = m
            lastResult = "Failed at \(r["stage"] as? String ?? "?") · \(Self.short(Date()))"
            notify(id: "hub-refresh-failed", title: "Hub refresh failed: \(Self.stageName(r["stage"] as? String))",
                   body: m + " Open Hub ▸ Settings ▸ Refresh log for details.")
        }
        UserDefaults.standard.set(lastResult, forKey: Self.lastResultKey)
        scheduleExpiryWarning()
        scheduleBackgroundRefresh()
        return r
    }

    /// On every foreground: refresh when Hub has under 3 days left, or it's been 24 h since the last success.
    func foregroundCheck() {
        guard available else { return }
        Task {
            await importPlacedPairingFileIfAny()
            await refreshStatus()
            guard signedIn else { return }
            let stale = (lastRefreshOK.map { Date().timeIntervalSince($0) > 86400 } ?? true)
            if (hubDaysLeft ?? 0) < 3 || stale {
                await refresh(reason: "foreground")
            } else {
                scheduleExpiryWarning()
            }
        }
    }

    // MARK: background (BGAppRefresh + BGProcessing, best effort; iOS picks the time)

    private func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.bgTaskID, using: nil) { task in
            Task { @MainActor in
                let work = Task { await AkimboEngine.shared.refresh(reason: "background") }
                task.expirationHandler = { work.cancel() }
                let r = await work.value
                task.setTaskCompleted(success: r["ok"] as? Bool == true)
            }
        }
        scheduleBackgroundRefresh()
    }

    func scheduleBackgroundRefresh() {
        let req = BGProcessingTaskRequest(identifier: Self.bgTaskID)
        req.requiresNetworkConnectivity = true
        req.requiresExternalPower = false
        req.earliestBeginDate = Date().addingTimeInterval(12 * 3600)
        do { try BGTaskScheduler.shared.submit(req) } catch { NSLog("[hub] BG submit failed: \(error)") }
    }

    // MARK: notifications

    func requestNotificationPermission() {
        if AkimboConfig.isDemo { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    /// "Hub expires in 2 days" at T-2d (and T-1d), rescheduled after every refresh.
    func scheduleExpiryWarning() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["hub-expiry-2d", "hub-expiry-1d"])
        guard let expiry = AkimboFeed.hubSignatureExpiry() else { return }
        for (id, days) in [("hub-expiry-2d", 2.0), ("hub-expiry-1d", 1.0)] {
            let at = expiry.addingTimeInterval(-days * 86400)
            guard at > Date() else { continue }
            let c = UNMutableNotificationContent()
            c.title = "Hub expires in \(Int(days)) day\(days == 1 ? "" : "s")"
            c.body = "Open Hub with Tailscale on so it can refresh itself and your apps."
            let trig = UNTimeIntervalNotificationTrigger(timeInterval: at.timeIntervalSinceNow, repeats: false)
            center.add(UNNotificationRequest(identifier: id, content: c, trigger: trig))
        }
        if let d = hubDaysLeft, d < 2 {
            notify(id: "hub-expiry-now", title: "Hub expires \(d <= 0 ? "today" : "tomorrow")",
                   body: "Turn Tailscale on and open Hub to refresh it.")
        }
    }

    private func notify(id: String, title: String, body: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
    }

    // MARK: certificate for LiveContainer's own guest-app signing

    /// The signer stores its certificate in Hub's keychain group; LiveContainer needs it to sign guest apps.
    private func importSigningCertificate() {
        func read(_ account: String) -> Data? {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
                                    kSecAttrService as String: "com.kdt.livecontainer",
                                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny]
            var item: CFTypeRef?
            return SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess ? item as? Data : nil
        }
        guard let cert = read("signingCertificate") else {
            appendLog("certificate", "no signing certificate in the keychain yet")
            return
        }
        let pw = read("signingCertificatePassword").flatMap { String(data: $0, encoding: .utf8) } ?? ""
        LCUtils.appGroupUserDefault.set(cert, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(pw, forKey: "LCCertificatePassword")
        LCUtils.appGroupUserDefault.set(NSDate.now, forKey: "LCCertificateUpdateDate")
        UserDefaults.standard.set(LCSharedUtils.appGroupID(), forKey: "LCAppGroupID")
        appendLog("certificate", "Hub now signs its apps with this certificate")
    }

    // MARK: events + log

    private func handleEvent(_ json: String) {
        guard let e = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return }
        switch e["event"] as? String {
        case "log":
            if let line = e["line"] as? String { mergeLog([line]) }
        case "twoFactor":
            let phones = (e["phones"] as? [[String: Any]] ?? []).compactMap { $0["number"] as? String }
            twoFactor = TwoFactorPrompt(kind: e["kind"] as? String ?? "trustedDevice", error: e["error"] as? String ?? "", phones: phones)
        default: break
        }
    }

    private func mergeLog(_ lines: [String]) {
        var seen = Set(log.suffix(200))
        for l in lines where !seen.contains(l) { log.append(l); seen.insert(l) }
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    func appendLog(_ stage: String, _ message: String) {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        mergeLog(["\(f.string(from: Date())) [hub][\(stage)] \(message)"])
    }

    // MARK: helpers

    static func message(_ r: [String: Any]) -> String {
        let stage = stageName(r["stage"] as? String)
        let err = r["error"] as? String ?? "Unknown error"
        return "\(stage): \(err)"
    }

    static func stageName(_ s: String?) -> String {
        switch s {
        case "anisette": return "Anisette (your server)"
        case "apple": return "Apple sign-in"
        case "2fa": return "Two-factor code"
        case "certificate": return "Certificate"
        case "profile": return "Provisioning profile"
        case "sign": return "Signing"
        case "install": return "Install"
        case "reflector": return "Reflector / pairing"
        case "launch": return "Built-in signer"
        case "setup": return "Setup"
        default: return s?.capitalized ?? "Refresh"
        }
    }

    static func json(_ obj: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }

    static func short(_ d: Date) -> String {
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short; return f.string(from: d)
    }
}
