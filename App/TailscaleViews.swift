import SafariServices
import SwiftUI

@MainActor enum AppTailnet {
    static let settings: TailnetSettings = {
        let settings = TailnetSettings()
        TailnetFactory.launchSettings(settings)
        return settings
    }()

    static let keeper = TailnetKeeper(settings: settings, defaultName: TailnetConfig.defaultName(TailnetHome.idiom),
                                      place: TailnetHome.place,
                                      make: { TailnetFactory.make(TailnetHome.config(idiom: TailnetHome.idiom, settings: settings)) })

    static let gate = keeper.gate()
}

struct TailscaleSection: View {
    let keeper: TailnetKeeper
    let host: String
    let onSwitch: (Bool) async -> Void
    @State private var name = ""
    @State private var nameProblem: String?
    @State private var asking = false
    @State private var signingIn = false
    @State private var switching = false

    private var builtIn: Binding<Bool> {
        Binding(get: { keeper.builtIn }, set: { on in
            switching = true
            Task {
                await onSwitch(on)
                switching = false
            }
        })
    }

    private var loginURL: URL? {
        if case .needsLogin(let url) = keeper.state { return url }
        return nil
    }

    private var signedOut: Bool {
        switch keeper.state {
        case .signedOut, .needsLogin: true
        default: false
        }
    }

    var body: some View {
        Section {
            if case .running(let device) = keeper.state {
                LabeledContent("Account") { Text(verbatim: device.login).accessibilityIdentifier("tsAccount") }
            }
            Toggle("Use Built-in Tailscale", isOn: builtIn)
                .disabled(switching)
                .accessibilityIdentifier("builtIn")
            if keeper.builtIn {
                LabeledContent("Control Server") { Text(verbatim: TailnetConfig.controlHost).accessibilityIdentifier("tsControl") }
                LabeledContent("Preferred Hostname") {
                    TextField("Hostname", text: $name)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { Task { await save() } }
                        .accessibilityIdentifier("tsHostname")
                }
                if let nameProblem { Text(verbatim: nameProblem).foregroundStyle(.red).accessibilityIdentifier("tsHostnameProblem") }
                if signedOut {
                    Button("Sign in to Tailscale") {
                        signingIn = true
                        keeper.signIn()
                    }
                    .accessibilityIdentifier("tsSignIn")
                    if let loginURL { Text(verbatim: loginURL.absoluteString).font(.footnote.monospaced()).accessibilityIdentifier("tsLoginURL") }
                }
                if keeper.hasNode || TailnetFactory.hasState(TailnetHome.folder) {
                    Button("Sign Out", role: .destructive) { asking = true }.accessibilityIdentifier("tsSignOut")
                }
            } else {
                Text("Assent uses this device's network. Turn on the Tailscale app's VPN.").accessibilityIdentifier("tsOff")
            }
        } header: {
            Text("Tailscale")
        }
        .onAppear { name = keeper.hostname }
        .onChange(of: keeper.hostname) { _, now in name = now }
        .alert("Sign out of Tailscale?", isPresented: $asking) {
            Button("Cancel", role: .cancel) {}
            Button("Sign out", role: .destructive) { Task { await keeper.signOut() } }
        } message: {
            Text("This closes this app's Tailscale device and deletes its keys here. Signing in again makes a new device, which you add on the broker once. Remove the old one in the Tailscale admin console.")
        }
        .sheet(isPresented: Binding(get: { signingIn && loginURL != nil }, set: { if !$0 { signingIn = false } })) {
            if let loginURL {
                VStack(spacing: 0) {
                    Text(verbatim: loginURL.absoluteString).font(.footnote.monospaced()).padding(8).accessibilityIdentifier("tsLoginURL")
                    SafariView(url: loginURL)
                }
            }
        }
        if keeper.builtIn {
            Section("Connection") {
                LabeledContent("State") { Text(verbatim: keeper.state.words).accessibilityIdentifier("tsState") }
                if keeper.state.isRunning, let status = keeper.status {
                    LabeledContent("Address") { Text(verbatim: status.device.address).accessibilityIdentifier("tsAddress") }
                    LabeledContent("Device") { Text(verbatim: status.device.name).accessibilityIdentifier("tsDevice") }
                    LabeledContent("Sign-in Expires") {
                        Text(verbatim: status.expiryWords { $0.formatted(date: .abbreviated, time: .shortened) }).accessibilityIdentifier("tsExpires")
                    }
                    LabeledContent("Relay") { Text(verbatim: status.relayWords).accessibilityIdentifier("tsRelay") }
                    LabeledContent("Devices") { Text(verbatim: String(status.devices)).accessibilityIdentifier("tsDevices") }
                    LabeledContent("UDP") { Text(verbatim: status.udp).accessibilityIdentifier("tsUDP") }
                }
            }
            if keeper.state.isRunning, let status = keeper.status {
                Section("Tailscale Connections") {
                    LabeledContent("Broker") { Text(verbatim: status.brokerRow(host: host)).accessibilityIdentifier("tsBroker") }
                }
            }
        }
    }

    private func save() async {
        if await keeper.saveHostname(name) {
            nameProblem = nil
        } else {
            nameProblem = TailnetSettings.hyphenSentence
            name = keeper.hostname
        }
    }
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
