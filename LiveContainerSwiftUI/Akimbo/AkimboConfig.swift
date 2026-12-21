//
//  AkimboConfig.swift
//  Modified by akimbohh for a private hub.
//
//  The only source this hub knows about. Both URLs are tailnet-only (Tailscale must be on).
//

import Foundation

enum AkimboConfig {
    static let sourceURL = URL(string: "https://mimo-vps.tail7a033f.ts.net:9443/source.json")!
    static let statusURL = URL(string: "https://mimo-vps.tail7a033f.ts.net:9443/status.json")!

    static let unreachableMessage = "Can't reach your server — is Tailscale on?"
    static let hubShortcutSuffix = " (Hub)"

    /// `-AkimboDemo 1` (launch argument): use the bundled sample feed instead of the network.
    /// Only used for CI simulator screenshots, where the tailnet is not reachable.
    static var isDemo: Bool { UserDefaults.standard.bool(forKey: "AkimboDemo") }

    /// `-AkimboTab builds|apps|settings` (launch argument): open on that tab (CI screenshots).
    static var launchTab: LCTabIdentifier? {
        switch UserDefaults.standard.string(forKey: "AkimboTab")?.lowercased() {
        case "builds": return .sources
        case "apps": return .apps
        case "settings": return .settings
        default: return nil
        }
    }
}
