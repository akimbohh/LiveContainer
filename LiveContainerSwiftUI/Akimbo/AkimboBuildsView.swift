//
//  AkimboBuildsView.swift
//  Modified by akimbohh for a private hub.
//
//  "Builds" tab (replaces upstream's Sources tab): every build the server keeps, per app.
//

import SwiftUI

struct AkimboBuildsView: View {
    @ObservedObject private var feed = AkimboFeed.shared
    @EnvironmentObject private var sharedModel: SharedModel
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("AkimboBuildsSort") private var sortRaw = AkimboBuildSort.newest.rawValue
    @AppStorage(AkimboHub.hiddenFromAppsKey, store: LCUtils.appGroupUserDefault) private var hiddenRaw = ""

    @State private var pendingDelete: PendingDelete?
    @State private var errorText: String?

    private struct PendingDelete: Identifiable {
        let id = UUID()
        let title: String
        let apps: [LCAppModel]
    }

    private var sort: AkimboBuildSort { AkimboBuildSort(rawValue: sortRaw) ?? .newest }

    var body: some View {
        NavigationView {
            List {
                if feed.reachable == false {
                    Section {
                        AkimboUnreachableBanner { Task { await feed.refresh() } }
                    }
                }
                if feed.apps.isEmpty {
                    Section {
                        Text(feed.isLoading ? "Loading builds…" : "No builds yet.")
                            .foregroundColor(.secondary)
                    }
                }
                ForEach(feed.apps) { app in
                    Section {
                        ForEach(feed.sortedVersions(app, by: sort)) { version in
                            row(app: app, version: version)
                        }
                    } header: {
                        header(app)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { await feed.refresh() }
            .navigationTitle("Builds")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort by", selection: $sortRaw) {
                            ForEach(AkimboBuildSort.allCases, id: \.rawValue) { s in
                                Label(s.title, systemImage: s.symbol).tag(s.rawValue)
                            }
                        }
                    } label: {
                        Label("Sort by", systemImage: "arrow.up.arrow.down")
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    if feed.isLoading {
                        ProgressView()
                    }
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .task { await feed.refreshIfStale() }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                Task { await feed.refreshIfStale() }
            }
        }
        .confirmationDialog(pendingDelete?.title ?? "", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible) {
            if let pending = pendingDelete {
                Button("Delete from Hub", role: .destructive) { delete(pending.apps, data: false) }
                Button("Delete from Hub and its data", role: .destructive) { delete(pending.apps, data: true) }
                Button("lc.common.cancel".loc, role: .cancel) { pendingDelete = nil }
            }
        } message: {
            Text("The build stays listed here and can be installed again.")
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

    private func header(_ app: AkimboSourceApp) -> some View {
        let installedIcon = (sharedModel.apps + sharedModel.hiddenApps)
            .first { $0.bundleIdentifier == app.bundleIdentifier }?.appInfo.iconIsDarkIcon(false)
        return HStack(spacing: 10) {
            AkimboIcon(image: feed.icon(for: app.bundleIdentifier) ?? installedIcon, remoteURL: app.iconURL, name: app.name, size: 28)
            Text(app.name)
                .font(.headline)
                .foregroundColor(.primary)
                .textCase(nil)
            Spacer()
            Text("\(app.versions.count) build\(app.versions.count == 1 ? "" : "s")")
                .font(.caption)
                .textCase(nil)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func row(app: AkimboSourceApp, version: AkimboVersion) -> some View {
        let installed = AkimboHub.installed(version, bundleId: app.bundleIdentifier, in: sharedModel)
        let isInstalled = !installed.isEmpty
        let shown = installed.contains { AkimboHub.isShown($0, hiddenRaw: hiddenRaw) }

        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(version.title)
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
                HStack(spacing: 6) {
                    if let date = version.parsedDate {
                        Text(date, style: .date)
                    }
                    if let size = AkimboFeed.formatSize(version.size) {
                        Text("·")
                        Text(size)
                    }
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }
            Spacer()
            if isInstalled {
                Text("Installed")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.green.opacity(0.18)))
                    .foregroundColor(.green)
                if !shown {
                    Image(systemName: "eye.slash")
                        .foregroundColor(.secondary)
                        .accessibilityLabel("Hidden from Apps")
                }
            } else {
                Button {
                    AkimboHub.install(version)
                } label: {
                    Text("Install")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if isInstalled {
                Button(role: .destructive) {
                    askDelete(app: app, version: version, installed: installed)
                } label: {
                    Label("lc.common.delete".loc, systemImage: "trash")
                }
            }
            Button {
                AkimboHub.install(version)
            } label: {
                Label("Install", systemImage: "arrow.down.circle")
            }
            .tint(.accentColor)
        }
        .swipeActions(edge: .leading) {
            if isInstalled {
                Button {
                    setShown(installed, !shown)
                } label: {
                    Label(shown ? "Hide from Apps" : "Show in Apps", systemImage: shown ? "eye.slash" : "eye")
                }
                .tint(.indigo)
            }
        }
        .contextMenu {
            Button {
                AkimboHub.install(version)
            } label: {
                Label(isInstalled ? "Install again" : "Install", systemImage: "arrow.down.circle")
            }
            if isInstalled {
                Button {
                    setShown(installed, !shown)
                } label: {
                    Label("Show in Apps", systemImage: shown ? "checkmark.circle.fill" : "circle")
                }
                Button(role: .destructive) {
                    askDelete(app: app, version: version, installed: installed)
                } label: {
                    Label("lc.common.delete".loc, systemImage: "trash")
                }
            }
        }
    }

    private func setShown(_ apps: [LCAppModel], _ shown: Bool) {
        var raw = hiddenRaw
        for app in apps {
            if let path = app.appInfo.relativeBundlePath {
                raw = AkimboHub.setting(raw, path: path, shown: shown)
            }
        }
        hiddenRaw = raw
    }

    private func askDelete(app: AkimboSourceApp, version: AkimboVersion, installed: [LCAppModel]) {
        pendingDelete = PendingDelete(title: "Delete \(app.name) \(version.title)?", apps: installed)
    }

    private func delete(_ apps: [LCAppModel], data: Bool) {
        pendingDelete = nil
        for app in apps {
            if app.isAppRunning {
                errorText = "\(app.displayName) is running. Close it first."
                continue
            }
            do {
                try AkimboHub.uninstall(app, deleteData: data)
                if let path = app.appInfo.relativeBundlePath {
                    hiddenRaw = AkimboHub.setting(hiddenRaw, path: path, shown: true)
                }
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

struct AkimboUnreachableBanner: View {
    var retry: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .font(.title3)
                .foregroundColor(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(AkimboConfig.unreachableMessage)
                    .font(.subheadline.weight(.semibold))
                Text("Showing the last copy we saved.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("Retry", action: retry)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        }
        .padding(.vertical, 4)
    }
}
