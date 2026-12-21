//
//  AkimboAppGrid.swift
//  Modified by akimbohh for a private hub.
//
//  Home-screen style grid shown inside upstream's LCAppListView (which keeps doing the
//  installing, JIT, multitask and error plumbing). Only apps with "Show in Apps" on appear.
//

import SwiftUI

struct AkimboAppGrid: View {
    let apps: [LCAppModel]
    let delegate: LCAppBannerDelegate & LCAppModelDelegate

    @AppStorage(AkimboHub.hiddenFromAppsKey, store: LCUtils.appGroupUserDefault) private var hiddenRaw = ""
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkModeIcon = false
    @EnvironmentObject private var sharedModel: SharedModel
    @ObservedObject private var feed = AkimboFeed.shared

    @State private var errorText: String?
    @State private var standaloneApp: LCAppModel?

    private var visible: [LCAppModel] { apps.filter { AkimboHub.isShown($0, hiddenRaw: hiddenRaw) } }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: SharedModel.isPhone ? 4 : 6)
    }

    var body: some View {
        VStack(spacing: 16) {
            if visible.isEmpty && AkimboConfig.isDemo && !feed.apps.isEmpty {
                // CI screenshots only: the simulator has nothing installed.
                LazyVGrid(columns: columns, spacing: 22) {
                    ForEach(feed.apps) { app in
                        AkimboGridLabel(icon: feed.icon(for: app.bundleIdentifier), remoteURL: app.iconURL, name: app.name, busy: false, running: false)
                    }
                }
            } else if visible.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "square.grid.3x3")
                        .font(.system(size: 40, weight: .light))
                        .foregroundColor(.secondary)
                    Text("Nothing here yet — open Builds to install an app.")
                        .multilineTextAlignment(.center)
                        .foregroundColor(.secondary)
                    if sharedModel.multiLCStatus != 2 {
                        Button("Open Builds") {
                            withAnimation { sharedModel.selectedTab = .sources }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 80)
            } else {
                LazyVGrid(columns: columns, spacing: 22) {
                    ForEach(visible, id: \.self) { app in
                        AkimboGridCell(model: app, customIcon: feed.icon(for: app.bundleIdentifier), darkModeIcon: darkModeIcon,
                                       onError: { errorText = $0 },
                                       onRemove: { hide(app) },
                                       onAddToHomeScreen: { Task { await addToHomeScreen(app) } },
                                       onStandalone: { standaloneApp = app },
                                       onSettings: { delegate.openNavigationView(view: AnyView(LCAppSettingsView(model: app))) })
                    }
                }
            }
            let hiddenCount = apps.count - visible.count
            if hiddenCount > 0 {
                Text("\(hiddenCount) installed app\(hiddenCount == 1 ? " is" : "s are") hidden — turn on Show in Apps in Builds.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 16)
        .confirmationDialog("Add standalone", isPresented: Binding(
            get: { standaloneApp != nil },
            set: { if !$0 { standaloneApp = nil } }
        ), titleVisibility: .visible) {
            if let app = standaloneApp {
                Button("Install \(app.displayName) standalone") { addStandalone(app) }
                Button("lc.common.cancel".loc, role: .cancel) { standaloneApp = nil }
            }
        } message: {
            let e = AkimboEngine.shared
            Text("Uses one of your \(e.activeAppsLimit) app slots (\(e.activeApps) used) and an App ID (\(e.appIDsThisWeek) of 10 used this week). Hub signs and installs it, and keeps it refreshed.")
        }
        .alert("lc.common.error".loc, isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )) {
            Button("lc.common.ok".loc) { errorText = nil }
        } message: {
            Text(errorText ?? "")
        }
    }

    private func hide(_ app: LCAppModel) {
        guard let path = app.appInfo.relativeBundlePath else { return }
        withAnimation {
            hiddenRaw = AkimboHub.setting(hiddenRaw, path: path, shown: false)
        }
    }

    /// Upstream's "Create App Clip" web-clip profile, relabelled "<Name> (Hub)".
    private func addToHomeScreen(_ app: LCAppModel) async {
        guard let style = await delegate.promptForGeneratedIconStyle() else { return }
        guard let profile = app.appInfo.generateWebClipConfig(withContainerId: app.uiSelectedContainer?.folderName, iconStyle: style) else {
            errorText = CocoaError(.propertyListWriteInvalid).localizedDescription
            return
        }
        let label = app.displayName + AkimboConfig.hubShortcutSuffix
        do {
            let iconPNG = feed.icon(for: app.bundleIdentifier)?.pngData()
            let relabelled = Self.relabel(profile as Any, label: label, icon: iconPNG)
            let data = try PropertyListSerialization.data(fromPropertyList: relabelled, format: .xml, options: 0)
            delegate.installMdm(data: data)
        } catch {
            errorText = error.localizedDescription
        }
    }

    /// Renames the web clip to "<Name> (Hub)" and, when the feed has a custom icon, uses it for the clip.
    static func relabel(_ object: Any, label: String, icon: Data? = nil) -> Any {
        if let dict = object as? [String: Any] {
            var out: [String: Any] = [:]
            for (key, value) in dict {
                if key == "Label" || key == "PayloadDisplayName" {
                    out[key] = label
                } else if key == "Icon", let icon, value is Data {
                    out[key] = icon
                } else {
                    out[key] = relabel(value, label: label, icon: icon)
                }
            }
            return out
        }
        if let array = object as? [Any] {
            return array.map { relabel($0, label: label, icon: icon) }
        }
        return object
    }

    private func addStandalone(_ app: LCAppModel) {
        standaloneApp = nil
        guard let url = feed.downloadURL(bundleId: app.bundleIdentifier, version: app.version) else {
            errorText = "\(app.displayName) isn't in your server's builds, so there's no IPA to hand to SideStore."
            return
        }
        Task {
            if let err = await AkimboHub.installStandalone(downloadURL: url) {
                errorText = err
            }
        }
    }
}

private struct AkimboGridCell: View {
    @ObservedObject var model: LCAppModel
    var customIcon: UIImage?
    var darkModeIcon: Bool
    var onError: (String) -> Void
    var onRemove: () -> Void
    var onAddToHomeScreen: () -> Void
    var onStandalone: () -> Void
    var onSettings: () -> Void

    var body: some View {
        Button {
            launch()
        } label: {
            AkimboGridLabel(icon: customIcon ?? model.appInfo.iconIsDarkIcon(darkModeIcon), remoteURL: nil,
                            name: model.displayName, busy: model.isSigningInProgress, running: model.isAppRunning)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive, action: onRemove) {
                Label("Remove", systemImage: "minus.circle")
            }
            Button(action: onAddToHomeScreen) {
                Label("Add to Home Screen", systemImage: "plus.app")
            }
            Button(action: onStandalone) {
                Label("Add standalone", systemImage: "arrow.down.app")
            }
            Divider()
            Button(action: onSettings) {
                Label("lc.tabView.settings".loc, systemImage: "gear")
            }
        }
    }

    /// Same steps as upstream's banner run button.
    private func launch() {
        if #available(iOS 16.0, *),
           let folder = model.uiSelectedContainer?.folderName,
           MultitaskManager.isUsing(container: folder) {
            var found = false
            if #available(iOS 16.1, *) {
                found = MultitaskWindowManager.openExistingAppWindow(dataUUID: folder)
            }
            if !found {
                found = MultitaskDockManager.shared.bringMultitaskViewToFront(uuid: folder)
            }
            if found { return }
        }
        Task {
            if model.appInfo.isLocked && !DataManager.shared.model.isHiddenAppUnlocked {
                do {
                    if !(try await LCUtils.authenticateUser()) { return }
                } catch {
                    onError(error.localizedDescription)
                    return
                }
            }
            do {
                try await model.runApp()
            } catch {
                onError(error.localizedDescription)
            }
        }
    }
}

struct AkimboGridLabel: View {
    var icon: UIImage?
    var remoteURL: String?
    var name: String
    var busy: Bool
    var running: Bool

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                AkimboIcon(image: icon, remoteURL: remoteURL, name: name, size: 62)
                    .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                    .opacity(busy ? 0.45 : 1)
                if busy {
                    ProgressView()
                }
            }
            HStack(spacing: 3) {
                if running {
                    Circle().fill(Color.green).frame(width: 5, height: 5)
                }
                Text(name)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundColor(.primary)
            }
            .frame(maxWidth: 76)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}
