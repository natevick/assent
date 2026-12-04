import SwiftUI

@main
struct BrokerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = EnrollModel()

    var body: some Scene {
        WindowGroup { RootView(model: model).environment(delegate.router) }
    }
}

struct RootView: View {
    let model: EnrollModel
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            switch model.state {
            case .loading: ProgressView()
            case .unreadable: ContentUnavailableView("Keychain unavailable", systemImage: "lock", description: Text("Unlock this device and open the app again."))
            case .notEnrolled: NavigationStack { EnrollView(model: model) }
            case .enrolled(let enrollment): BrokerView(enroll: model, enrollment: enrollment).id(enrollment.deviceID)
            }
        }
        .task { model.load() }
        .onChange(of: phase) { _, now in
            if now == .active, model.state == .unreadable { model.load() }
        }
        .task {
            while !Task.isCancelled {
                AppTailnet.keeper.tick()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }
}

struct EnrollView: View {
    @Bindable var model: EnrollModel

    var body: some View {
        Form {
            Section {
                TextField("Broker host", text: $model.host)
                    .keyboardType(.URL)
                    .accessibilityIdentifier("host")
                TextField("Code", text: $model.code)
                    .textInputAutocapitalization(.characters)
                    .font(.body.monospaced())
                    .accessibilityIdentifier("code")
                TextField("Name for this device", text: $model.label)
                    .accessibilityIdentifier("label")
            } footer: {
                Text("Run broker-web enroll at the box to get a code. It works once, for 10 minutes.")
            }
            .autocorrectionDisabled()
            Section {
                Button(model.busy ? "Enrolling…" : "Enroll") { Task { await model.enroll() } }
                    .disabled(!model.ready)
                    .accessibilityIdentifier("enroll")
            } footer: {
                VStack(alignment: .leading) {
                    if model.needsTailnet { Text("Sign in to Tailscale first.").accessibilityIdentifier("enrollNeedsTailscale") }
                    if let problem = model.problem {
                        Text(verbatim: problem).foregroundStyle(.red).accessibilityIdentifier("problem")
                    }
                }
            }
            TailscaleSection(keeper: AppTailnet.keeper, host: model.host.trimmingCharacters(in: .whitespaces)) { on in
                await AppTailnet.keeper.setBuiltIn(on)
            }
        }
        .textInputAutocapitalization(.never)
        .disabled(model.busy)
        .navigationTitle("Enroll")
    }
}

struct EnrolledView: View {
    let model: EnrollModel
    let enrollment: Enrollment
    let onForget: () -> Void
    @State private var confirming = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Broker") { Text(verbatim: enrollment.host) }
                LabeledContent("Name") { Text(verbatim: enrollment.label) }
                LabeledContent("Device") { Text(verbatim: enrollment.deviceID).monospaced().accessibilityIdentifier("device") }
            }
            Section {
                Button("Forget this enrollment", role: .destructive) { confirming = true }
            } footer: {
                VStack(alignment: .leading) {
                    Text("This deletes the keys here. Also run broker-web devices revoke at the box.")
                    if let problem = model.problem { Text(verbatim: problem).foregroundStyle(.red) }
                }
            }
        }
        .navigationTitle("This device")
        .confirmationDialog("Delete this device's keys?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Delete keys", role: .destructive) { onForget(); model.forget() }
        }
    }
}
