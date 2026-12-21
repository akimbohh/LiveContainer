//
//  AkimboSettingsSections.swift
//  Modified by akimbohh for a private hub.
//
//  Added to the top of upstream's Settings: "Your server" health + the Tweaks row
//  (Tweaks used to be its own tab).
//

import SwiftUI

struct AkimboServerSection: View {
    @ObservedObject private var feed = AkimboFeed.shared

    var body: some View {
        Section {
            statusRow("Server", systemImage: "server.rack", ok: feed.reachable,
                      detail: feed.reachable == false ? "Unreachable" : (feed.reachable == true ? "Reachable" : "Checking…"))
            statusRow("Anisette", systemImage: "key", ok: feed.status?.anisette?.ok,
                      detail: label(feed.status?.anisette?.ok))
            statusRow("Reflector", systemImage: "arrow.triangle.2.circlepath", ok: feed.status?.reflector?.ok,
                      detail: feed.status?.reflector?.ip ?? label(feed.status?.reflector?.ok))
            signatureRow
            HStack {
                Label("Last refresh", systemImage: "clock")
                Spacer()
                if let date = feed.lastRefresh {
                    Text(date, style: .relative).foregroundColor(.secondary) + Text(" ago").foregroundColor(.secondary)
                } else {
                    Text("Never").foregroundColor(.secondary)
                }
            }
            Button {
                Task { await feed.refresh() }
            } label: {
                HStack {
                    Label("Refresh now", systemImage: "arrow.clockwise")
                    if feed.isLoading {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(feed.isLoading)
        } header: {
            Text("Your server")
        } footer: {
            if feed.reachable == false {
                Text(AkimboConfig.unreachableMessage + " Open the Tailscale app, switch it on, then tap Refresh now.")
            } else {
                Text("mimo-vps on your tailnet. Builds and status come from there.")
            }
        }
        .task { await feed.refreshIfStale() }
    }

    private var signatureRow: some View {
        let expiry = AkimboFeed.hubSignatureExpiry()
        let days = expiry.map { Int(floor($0.timeIntervalSinceNow / 86400)) }
        let demoDays = AkimboConfig.isDemo ? 6 : nil
        let shownDays = days ?? demoDays
        return HStack {
            Label("Hub signature", systemImage: "signature")
            Spacer()
            if let shownDays {
                Text(shownDays < 0 ? "Expired" : "\(shownDays) day\(shownDays == 1 ? "" : "s") left")
                    .foregroundColor(shownDays <= 1 ? .red : (shownDays <= 2 ? .orange : .secondary))
            } else {
                Text("Unknown").foregroundColor(.secondary)
            }
        }
    }

    private func label(_ ok: Bool?) -> String {
        switch ok {
        case .some(true): return "OK"
        case .some(false): return "Down"
        case .none: return "—"
        }
    }

    private func statusRow(_ title: String, systemImage: String, ok: Bool?, detail: String) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            Text(detail).foregroundColor(.secondary)
            Image(systemName: ok == true ? "checkmark.circle.fill" : (ok == false ? "xmark.octagon.fill" : "circle.dotted"))
                .foregroundColor(ok == true ? .green : (ok == false ? .red : .secondary))
        }
    }
}

struct AkimboTweaksSection: View {
    var body: some View {
        Section {
            NavigationLink(destination: LCTweakFolderView(baseUrl: LCPath.tweakPath, isRoot: true)) {
                Label("lc.tabView.tweaks".loc, systemImage: "wrench.and.screwdriver")
            }
        }
    }
}
