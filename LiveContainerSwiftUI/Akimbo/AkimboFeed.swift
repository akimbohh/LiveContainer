//
//  AkimboFeed.swift
//  Modified by akimbohh for a private hub.
//
//  Loads the hardwired AltStore-format source + status.json, keeps the last good copy on disk,
//  and answers "is this build installed in the hub?" questions for the Builds and Apps tabs.
//

import Foundation
import SwiftUI

// MARK: - Server contract

struct AkimboSource: Codable {
    var name: String?
    var apps: [AkimboSourceApp]
}

struct AkimboSourceApp: Codable, Identifiable, Hashable {
    var bundleIdentifier: String
    var name: String
    var iconURL: String?
    var localizedDescription: String?
    var versions: [AkimboVersion]

    var id: String { bundleIdentifier }
}

struct AkimboVersion: Codable, Hashable, Identifiable {
    var version: String
    var buildVersion: String?
    var date: String?
    var downloadURL: String
    var size: Int64?
    var sha256: String?
    var minOSVersion: String?
    var localizedDescription: String?

    var id: String { "\(version)|\(buildVersion ?? "")|\(downloadURL)" }
    var parsedDate: Date? { AkimboFeed.parseDate(date) }

    var title: String {
        if let buildVersion, !buildVersion.isEmpty, buildVersion != version {
            return "\(version) (\(buildVersion))"
        }
        return version
    }
}

struct AkimboStatus: Codable {
    struct Part: Codable {
        var ok: Bool?
        var url: String?
        var client_info: String?
        var ip: String?
    }
    struct App: Codable {
        var bundle_id: String?
        var name: String?
        var latest: String?
        var published_at: String?
    }
    var updated: String?
    var anisette: Part?
    var reflector: Part?
    var apps: [App]?
}

enum AkimboBuildSort: String, CaseIterable {
    case newest
    case version

    var title: String { self == .newest ? "Newest" : "Version" }
    var symbol: String { self == .newest ? "calendar" : "number" }
}

// MARK: - Store

@MainActor
final class AkimboFeed: ObservableObject {
    static let shared = AkimboFeed()

    @Published var source: AkimboSource?
    @Published var status: AkimboStatus?
    /// nil = not checked yet this session.
    @Published var reachable: Bool?
    @Published var lastRefresh: Date?
    @Published var isLoading = false
    /// Custom per-app icons from the feed (iconURL), cached on disk; keyed by bundle id.
    @Published private(set) var icons: [String: UIImage] = [:]

    private var lastAttempt = Date.distantPast
    private static let lastRefreshKey = "AkimboLastRefresh"

    private init() {
        if AkimboConfig.isDemo {
            applyDemo()
            return
        }
        if let data = try? Data(contentsOf: Self.cacheURL("source.json")) {
            source = try? JSONDecoder().decode(AkimboSource.self, from: data)
        }
        if let data = try? Data(contentsOf: Self.cacheURL("status.json")) {
            status = try? JSONDecoder().decode(AkimboStatus.self, from: data)
        }
        lastRefresh = UserDefaults.standard.object(forKey: Self.lastRefreshKey) as? Date
        loadCachedIcons()
    }

    /// The app's custom icon from the feed, if it has one (preferred over the icon inside the IPA).
    func icon(for bundleId: String) -> UIImage? { icons[bundleId] }

    private static func iconFile(_ app: AkimboSourceApp) -> URL? {
        guard let s = app.iconURL, !s.isEmpty else { return nil }
        // Name by URL so a new icon (new URL or ?v=) is fetched again.
        let key = s.unicodeScalars.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1.value)) &* 1099511628211 }
        return cacheURL("icon-\(app.bundleIdentifier)-\(String(key, radix: 16)).png")
    }

    private func loadCachedIcons() {
        var out: [String: UIImage] = [:]
        for app in apps {
            if let f = Self.iconFile(app), let img = UIImage(contentsOfFile: f.path) { out[app.bundleIdentifier] = img }
        }
        icons = out
    }

    private func fetchIcons() async {
        for app in apps {
            guard let f = Self.iconFile(app), let url = URL(string: app.iconURL ?? "") else { continue }
            if !FileManager.default.fileExists(atPath: f.path) {
                guard let data = await Self.fetch(url), UIImage(data: data) != nil else { continue }
                try? data.write(to: f, options: .atomic)
            }
        }
        loadCachedIcons()
    }

    var apps: [AkimboSourceApp] { source?.apps ?? [] }

    /// Refresh unless one ran in the last few seconds (tab switches + foreground both call this).
    func refreshIfStale() async {
        if Date().timeIntervalSince(lastAttempt) > 5 {
            await refresh()
        }
    }

    func refresh() async {
        if AkimboConfig.isDemo {
            applyDemo()
            return
        }
        if isLoading { return }
        isLoading = true
        lastAttempt = Date()
        defer { isLoading = false }

        async let sourceData = Self.fetch(AkimboConfig.sourceURL)
        async let statusData = Self.fetch(AkimboConfig.statusURL)
        let (s, st) = await (sourceData, statusData)

        var gotAnything = false
        if let s, let decoded = try? JSONDecoder().decode(AkimboSource.self, from: s) {
            source = decoded
            try? s.write(to: Self.cacheURL("source.json"), options: .atomic)
            gotAnything = true
        }
        if let st, let decoded = try? JSONDecoder().decode(AkimboStatus.self, from: st) {
            status = decoded
            try? st.write(to: Self.cacheURL("status.json"), options: .atomic)
            gotAnything = true
        }
        reachable = gotAnything
        await fetchIcons()
        if gotAnything {
            lastRefresh = Date()
            UserDefaults.standard.set(lastRefresh, forKey: Self.lastRefreshKey)
        }
    }

    /// Download URL of the feed build matching an installed app (exact version, else newest).
    func downloadURL(bundleId: String, version: String?) -> URL? {
        guard let app = apps.first(where: { $0.bundleIdentifier == bundleId }) else { return nil }
        let match = app.versions.first(where: { $0.version == version }) ?? app.versions.first
        return match.flatMap { URL(string: $0.downloadURL) }
    }

    func sortedVersions(_ app: AkimboSourceApp, by sort: AkimboBuildSort) -> [AkimboVersion] {
        switch sort {
        case .newest:
            // Feed order is newest first; keep it stable for equal / missing dates.
            return app.versions.enumerated().sorted { a, b in
                let da = a.element.parsedDate ?? .distantPast
                let db = b.element.parsedDate ?? .distantPast
                return da == db ? a.offset < b.offset : da > db
            }.map(\.element)
        case .version:
            return app.versions.sorted { a, b in
                let c = Self.compareVersions(a.version, b.version)
                if c != .orderedSame { return c == .orderedDescending }
                return Self.compareVersions(a.buildVersion ?? "", b.buildVersion ?? "") == .orderedDescending
            }
        }
    }

    // MARK: helpers

    private static func fetch(_ url: URL) async -> Data? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return nil
        }
        return data
    }

    private static func cacheURL(_ name: String) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AkimboFeed", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }

    nonisolated static func parseDate(_ string: String?) -> Date? {
        guard let string, !string.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: string) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: string) { return d }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: String(string.prefix(10)))
    }

    /// Numeric, component-wise compare: "1.10.0" > "1.9.2"; missing parts count as 0.
    nonisolated static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        func parts(_ s: String) -> [Int] {
            s.split(whereSeparator: { !$0.isNumber }).map { Int($0) ?? 0 }
        }
        let pa = parts(a), pb = parts(b)
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0
            let y = i < pb.count ? pb[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return a.compare(b, options: .numeric)
    }

    nonisolated static func formatSize(_ bytes: Int64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// ExpirationDate of the running hub's own provisioning profile (nil when unsigned / simulator).
    nonisolated static func hubSignatureExpiry() -> Date? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8)),
              start.lowerBound < end.upperBound,
              let plist = try? PropertyListSerialization.propertyList(
                from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any] else {
            return nil
        }
        return plist["ExpirationDate"] as? Date
    }

    // MARK: demo data (CI screenshots only)

    private func applyDemo() {
        let json = """
        {"name":"Hub","apps":[
         {"bundleIdentifier":"com.eerimoq.Moblin","name":"Moblin","localizedDescription":"Live streaming",
          "versions":[
           {"version":"27.3.0","buildVersion":"412","date":"2026-12-20T18:04:00Z","downloadURL":"https://example.invalid/moblin-412.ipa","size":48234496},
           {"version":"27.2.1","buildVersion":"405","date":"2026-12-17T09:30:00Z","downloadURL":"https://example.invalid/moblin-405.ipa","size":48011264},
           {"version":"27.2.0","buildVersion":"399","date":"2026-12-12T21:12:00Z","downloadURL":"https://example.invalid/moblin-399.ipa","size":47906816}]},
         {"bundleIdentifier":"com.akimbo.notes","name":"Field Notes","localizedDescription":"Notes",
          "versions":[
           {"version":"1.4","buildVersion":"23","date":"2026-12-19T11:00:00Z","downloadURL":"https://example.invalid/notes-23.ipa","size":9437184},
           {"version":"1.3","buildVersion":"19","date":"2026-12-02T08:45:00Z","downloadURL":"https://example.invalid/notes-19.ipa","size":9214976}]}
        ]}
        """
        source = try? JSONDecoder().decode(AkimboSource.self, from: Data(json.utf8))
        status = AkimboStatus(
            updated: "2026-12-21T09:00:00Z",
            anisette: .init(ok: true, url: "https://mimo-vps.tail7a033f.ts.net:9443/anisette", client_info: nil, ip: nil),
            reflector: .init(ok: true, url: nil, client_info: nil, ip: "100.65.65.26"),
            apps: nil)
        reachable = true
        lastRefresh = Date()
        icons = AkimboDemoIcons.images
    }
}

// MARK: - Installed builds + "Show in Apps"

enum AkimboHub {
    /// Newline-separated relativeBundlePath list of installed apps hidden from the Apps grid.
    static let hiddenFromAppsKey = "AkimboHiddenFromApps"

    static func hiddenSet(_ raw: String) -> Set<String> {
        Set(raw.split(separator: "\n").map(String.init))
    }

    static func setting(_ raw: String, path: String, shown: Bool) -> String {
        var set = hiddenSet(raw)
        if shown { set.remove(path) } else { set.insert(path) }
        return set.sorted().joined(separator: "\n")
    }

    static func isShown(_ app: LCAppModel, hiddenRaw: String) -> Bool {
        guard let path = app.appInfo.relativeBundlePath else { return true }
        return !hiddenSet(hiddenRaw).contains(path)
    }

    static func buildNumber(_ app: LCAppModel) -> String? {
        app.appInfo.info()?["CFBundleVersion"] as? String
    }

    /// Installed hub apps that are exactly this feed build.
    static func installed(_ version: AkimboVersion, bundleId: String, in model: SharedModel) -> [LCAppModel] {
        (model.apps + model.hiddenApps).filter { app in
            guard app.bundleIdentifier == bundleId, app.version == version.version else { return false }
            guard let want = version.buildVersion, !want.isEmpty, let have = buildNumber(app) else { return true }
            return want == have
        }
    }

    /// Removes the app bundle from the hub (same steps as upstream's Uninstall), optionally its data.
    static func uninstall(_ app: LCAppModel, deleteData: Bool) throws {
        guard let bundlePath = app.appInfo.bundlePath() else { throw CocoaError(.fileNoSuchFile) }
        let containers = app.appInfo.containers
        try FileManager.default.removeItem(atPath: bundlePath)
        let model = DataManager.shared.model
        model.apps.removeAll { $0 == app }
        model.hiddenApps.removeAll { $0 == app }
        if deleteData {
            for container in containers {
                let dataUUID = container.folderName
                try? FileManager.default.removeItem(at: LCPath.dataPath.appendingPathComponent(dataUUID))
                LCUtils.removeAppKeychain(dataUUID: dataUUID)
                model.appDataFolderNames.removeAll { $0 == dataUUID }
            }
        }
    }

    /// Hands a feed build to LiveContainer's own installer (download → import → sign), like upstream's source view.
    static func install(_ version: AkimboVersion) {
        guard let url = URL(string: version.downloadURL) else { return }
        withAnimation {
            DataManager.shared.model.selectedTab = .apps
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NotificationCenter.default.post(name: NSNotification.InstallAppNotification, object: ["url": url])
        }
    }

    /// Phone-initiated standalone install through the embedded SideStore (uses a free-account app slot).
    static func installStandalone(downloadURL: URL, delegate: LCAppModelDelegate?) -> String? {
        guard UserDefaults.sideStoreExist() else {
            return "This hub build has no embedded SideStore. Install the LiveContainer+SideStore build to add apps standalone."
        }
        var comps = URLComponents()
        comps.scheme = "sidestore"
        comps.host = "install"
        comps.queryItems = [URLQueryItem(name: "url", value: downloadURL.absoluteString)]
        guard let url = comps.url else { return "Bad download URL" }
        // Same hand-off upstream uses for sidestore:// links (LCAppListView.handleURL).
        UserDefaults.standard.setValue(url.absoluteString, forKey: "launchAppUrlScheme")
        LCUtils.openSideStore(delegate: delegate)
        return nil
    }
}

// MARK: - Shared bits of UI

/// iOS 18+: sidebar-adaptable tabs (a tab bar on iPhone; Liquid Glass comes from the iOS 26+ SDK).
struct AkimboTabStyle: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.tabViewStyle(.sidebarAdaptable)
        } else {
            content
        }
    }
}

struct AkimboIcon: View {
    var image: UIImage?
    var remoteURL: String?
    var name: String
    var size: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
            } else if let remoteURL, let url = URL(string: remoteURL) {
                AsyncImage(url: url) { phase in
                    if let img = phase.image {
                        img.resizable().aspectRatio(contentMode: .fit)
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    private var placeholder: some View {
        let hue = Double(abs(name.hashValueStable) % 360) / 360.0
        return ZStack {
            LinearGradient(gradient: Gradient(colors: [Color(hue: hue, saturation: 0.55, brightness: 0.95),
                                    Color(hue: hue, saturation: 0.75, brightness: 0.70)]),
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: size * 0.46, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
        }
    }
}

private extension String {
    /// Deterministic across launches (String.hashValue is seeded per process).
    var hashValueStable: Int {
        unicodeScalars.reduce(5381) { ($0 &* 33) &+ Int($1.value) }
    }
}
