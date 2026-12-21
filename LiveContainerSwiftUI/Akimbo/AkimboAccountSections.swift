//
//  AkimboAccountSections.swift
//  Modified by akimbohh for a private hub.
//
//  Settings ▸ Apple ID (sign-in with 2FA, our anisette only), Refresh (Hub + standalone apps,
//  slots, App IDs), Pairing file + device IP (reflector), and the step-by-step refresh log.
//

import SwiftUI
import UniformTypeIdentifiers

struct AkimboAppleIDSection: View {
    @ObservedObject private var engine = AkimboEngine.shared
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        Section {
            if !engine.available && !AkimboConfig.isDemo {
                Text("This Hub build has no built-in signer. Install the Hub IPA that includes it to sign in.")
                    .foregroundColor(.secondary)
            } else if engine.signedIn {
                row("Apple ID", engine.appleID, "person.crop.circle")
                row("Team", engine.team.isEmpty ? "—" : engine.team, "person.2")
                row("Certificate", engine.certExpiry.map { "expires " + AkimboEngine.short($0) } ?? "—", "checkmark.seal")
                Button(role: .destructive) {
                    Task { await engine.signOut() }
                } label: {
                    Label("Sign Out", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .disabled(engine.busy != nil)
            } else {
                TextField("Apple ID email", text: $email)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                SecureField("Password", text: $password)
                    .textContentType(.password)
                Button {
                    Task { await engine.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password) }
                } label: {
                    HStack {
                        Label("Sign In", systemImage: "person.badge.key")
                        if engine.busy == "Signing in…" { Spacer(); ProgressView() }
                    }
                }
                .disabled(email.isEmpty || password.isEmpty || engine.busy != nil)
            }
            if let err = engine.lastError {
                Text(err).font(.footnote).foregroundColor(.red)
            }
        } header: {
            Text("Apple ID")
        } footer: {
            Text("Hub signs itself and your standalone apps with this Apple ID, using your own anisette server (mimo-vps on Tailscale). Your password stays in this iPhone's keychain. Only Hub makes certificates.")
        }
    }

    private func row(_ title: String, _ value: String, _ icon: String) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            Text(value).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
        }
    }
}

/// Presents the 2FA code sheet from the top of the app (sheets inside Form sections are unreliable).
struct AkimboTwoFactorPresenter: ViewModifier {
    @ObservedObject private var engine = AkimboEngine.shared
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .onReceive(engine.$twoFactor) { p in shown = p != nil }
            .onAppear {
                if engine.twoFactor != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { shown = true }
                }
            }
            .sheet(isPresented: $shown, onDismiss: {
                if engine.twoFactor != nil { Task { await engine.submitCode("cancel") } }
            }) {
                AkimboTwoFactorSheet(prompt: engine.twoFactor ?? .init(kind: "trustedDevice", error: "", phones: []))
            }
    }
}

private struct AkimboTwoFactorSheet: View {
    let prompt: AkimboEngine.TwoFactorPrompt
    @ObservedObject private var engine = AkimboEngine.shared
    @State private var code = ""

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("6-digit code", text: $code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .font(.title2.monospacedDigit())
                    if !prompt.error.isEmpty {
                        Text(prompt.error).foregroundColor(.red).font(.footnote)
                    }
                } footer: {
                    Text(prompt.kind == "sms"
                         ? "We texted a code to \(prompt.phones.first ?? "your trusted number")."
                         : "Enter the code shown on your other Apple devices.")
                }
                if prompt.kind == "trustedDevice" {
                    Section {
                        Button("Text me instead") { Task { await engine.textMeInstead() } }
                    }
                }
            }
            .navigationTitle("Verification code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("lc.common.cancel".loc) { Task { await engine.submitCode("cancel") } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Verify") { Task { await engine.submitCode(code) } }
                        .disabled(code.count < 6)
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct AkimboRefreshSection: View {
    @ObservedObject private var engine = AkimboEngine.shared

    var body: some View {
        Section {
            HStack {
                Label("Hub", systemImage: "app.badge.checkmark")
                Spacer()
                if let d = engine.hubDaysLeft {
                    Text(d < 0 ? "Expired" : "\(d) day\(d == 1 ? "" : "s") left")
                        .foregroundColor(d <= 1 ? .red : (d <= 2 ? .orange : .secondary))
                } else {
                    Text("Unknown").foregroundColor(.secondary)
                }
            }
            ForEach(Array(engine.apps.enumerated()), id: \.offset) { _, app in
                if app["isHub"] as? Bool != true {
                    HStack {
                        Label(app["name"] as? String ?? "App", systemImage: "app")
                        Spacer()
                        Text(Self.left(app["expires"] as? String)).foregroundColor(.secondary)
                    }
                }
            }
            HStack {
                Label("App slots", systemImage: "square.stack.3d.up")
                Spacer()
                Text("\(engine.activeApps) of \(engine.activeAppsLimit) used").foregroundColor(.secondary)
            }
            HStack {
                Label("App IDs this week", systemImage: "number")
                Spacer()
                Text("\(engine.appIDsThisWeek) of 10").foregroundColor(.secondary)
            }
            Button {
                Task { await engine.refresh(reason: "Refresh now") }
            } label: {
                HStack {
                    Label("Refresh now", systemImage: "arrow.triangle.2.circlepath")
                    if engine.busy == "Refreshing…" { Spacer(); ProgressView() }
                }
            }
            .disabled(engine.busy != nil || (!engine.signedIn && !AkimboConfig.isDemo))
            if let r = engine.lastResult {
                Text(r).font(.footnote).foregroundColor(.secondary)
            }
            NavigationLink(destination: AkimboLogView()) {
                Label("Refresh log", systemImage: "doc.text.magnifyingglass")
            }
        } header: {
            Text("Refresh")
        } footer: {
            Text("Hub re-signs itself and your standalone apps every few days (background, on open, or the “Refresh Hub” Shortcut). You get a notification 2 days before Hub expires and whenever a refresh fails.")
        }
    }

    static func left(_ iso: String?) -> String {
        guard let iso, let d = ISO8601DateFormatter().date(from: iso) else { return "—" }
        let days = Int(floor(d.timeIntervalSinceNow / 86400))
        return days < 0 ? "Expired" : "\(days)d left"
    }
}

struct AkimboConnectionSection: View {
    @ObservedObject private var engine = AkimboEngine.shared
    @State private var importing = false
    @AppStorage("AkimboDeviceIP", store: LCUtils.appGroupUserDefault) private var deviceIP = AkimboEngine.defaultDeviceIP

    var body: some View {
        Section {
            HStack {
                Label("Pairing file", systemImage: "link")
                Spacer()
                Text(engine.pairingFile ? "Installed" : "Missing")
                    .foregroundColor(engine.pairingFile ? .secondary : .orange)
            }
            Button {
                importing = true
            } label: {
                Label("Import pairing file", systemImage: "square.and.arrow.down")
            }
            .disabled(engine.busy != nil)
            HStack {
                Label("Device IP", systemImage: "network")
                Spacer()
                TextField(AkimboEngine.defaultDeviceIP, text: $deviceIP)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.numbersAndPunctuation)
                    .disableAutocorrection(true)
                    .foregroundColor(.secondary)
            }
        } header: {
            Text("Connection (advanced)")
        } footer: {
            Text("Installs reach this iPhone through the sidestore-reflector on Tailscale (\(AkimboEngine.defaultDeviceIP)); no LocalDevVPN. The pairing file normally comes from iloader on your PC.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.propertyList, .xml, .data, .item]) { result in
            if case .success(let url) = result {
                Task { await engine.importPairing(from: url) }
            }
        }
    }
}

struct AkimboLogView: View {
    @ObservedObject private var engine = AkimboEngine.shared

    var body: some View {
        ScrollView {
            Text(engine.log.isEmpty ? "Nothing yet. Each step (anisette, Apple sign-in, certificate, profile, signing, install, reflector) is logged here." : engine.log.joined(separator: "\n"))
                .font(.system(size: 11).monospaced())
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding()
        }
        .navigationTitle("Refresh log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = engine.log.joined(separator: "\n")
                } label: {
                    Label("lc.common.copy".loc, systemImage: "doc.on.doc")
                }
            }
        }
        .task { await engine.call("log") }
    }
}
