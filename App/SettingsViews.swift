import SwiftUI
import UIKit
import UserNotifications

struct ModeRow: View {
    let model: BrokerModel

    var body: some View {
        if let mode = model.state?.mode, !["", "normal"].contains(mode.mode) {
            ModeText(model: model, mode: mode)
        }
    }
}

struct ModeText: View {
    let model: BrokerModel
    let mode: BrokerState.Mode

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let label = ModeLabel(mode.mode, expiresAt: mode.expiresAt, at: model.serverDate(context.date))
            Text(verbatim: label.text)
                .bold()
                .monospacedDigit()
                .foregroundStyle(label.tone == .danger ? Color.red : label.tone == .warning ? .orange : .primary)
                .accessibilityIdentifier("mode")
        }
    }
}

struct SettingsView: View {
    let model: BrokerModel
    let enroll: EnrollModel
    let enrollment: Enrollment
    let onForget: () -> Void

    var body: some View {
        Form {
            if !model.usable { StatusRow(model: model) }
            ModeSection(model: model)
            NotificationSection()
            Section {
                NavigationLink("This device") { EnrolledView(model: enroll, enrollment: enrollment, onForget: onForget) }
                    .accessibilityIdentifier("settingsDevice")
                LabeledContent("Device") { Text(verbatim: enrollment.deviceID).monospaced().accessibilityIdentifier("settingsDeviceID") }
                Button("Lock now", systemImage: "lock") { model.lock() }.accessibilityIdentifier("lock")
            } header: {
                Text("Device")
            } footer: {
                Text("Locks after 1 hour idle, 12 hours at most.")
            }
            Section("About") {
                LabeledContent("Version") { Text(verbatim: model.about?.version ?? "…").accessibilityIdentifier("aboutVersion") }
                LabeledContent("Broker") { Text(model.usable ? "connected" : "offline") }
                if let about = model.about {
                    LabeledContent(about.mux.isEmpty ? "Machines" : about.mux) {
                        Text(verbatim: (["local"] + about.machines).joined(separator: ", "))
                    }
                    LabeledContent("Approvals from") { Text(verbatim: about.approvalMachines.isEmpty ? "none" : about.approvalMachines.joined(separator: ", ")) }
                }
            }
            TailscaleSection(keeper: AppTailnet.keeper, host: enrollment.host) { on in
                await AppTailnet.keeper.setBuiltIn(on) { await model.lockForSwitch() }
            }
        }
        .navigationTitle("Settings")
        .task(id: model.usable) { await model.loadAbout() }
    }
}

struct ModeSection: View {
    enum Ask: Equatable {
        case bypass(BypassDuration)
        case normal(from: String)
    }

    let model: BrokerModel
    @State private var duration = BypassDuration.quarter
    @State private var ask: Ask?

    private var current: String { model.state?.mode.mode ?? "" }

    var body: some View {
        Section {
            LabeledContent("Mode") {
                if let mode = model.state?.mode { ModeText(model: model, mode: mode) } else { Text("…") }
            }
            if let problem = model.modeProblem { Text(verbatim: problem).foregroundStyle(.red).accessibilityIdentifier("modeProblem") }
            if let notice = model.state?.notice, !notice.isEmpty { Text(verbatim: notice).foregroundStyle(.orange) }
            Button("Normal") { chooseNormal() }.accessibilityIdentifier("mode-normal")
            Button("Lockdown", role: .destructive) { set("lockdown", confirm: false) }.accessibilityIdentifier("mode-lockdown")
            Picker("Bypass for", selection: $duration) {
                ForEach(BypassDuration.allCases) { Text(verbatim: $0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Button("Start bypass…", role: .destructive) { chooseBypass() }.accessibilityIdentifier("mode-bypass")
        } header: {
            Text("Mode")
        } footer: {
            Text("In bypass, commands that would ask are allowed without asking.")
        }
        .disabled(!model.usable || model.settingMode)
        .alert(title, isPresented: asking, presenting: ask) { ask in
            Button("Cancel", role: .cancel) {}
            switch ask {
            case .bypass(let chosen): Button("Start bypass", role: .destructive) { set("bypass", chosen, confirm: true) }
            case .normal: Button("Set normal") { set("normal", confirm: true) }
            }
        } message: { ask in
            switch ask {
            case .bypass: Text("Commands that would ask are allowed without asking until it ends.")
            case .normal: Text("Normal mode lets policy allow commands again.")
            }
        }
    }

    private var asking: Binding<Bool> { Binding(get: { ask != nil }, set: { if !$0 { ask = nil } }) }

    private var title: Text {
        switch ask {
        case .bypass(let chosen): Text(verbatim: "Bypass approvals for \(chosen.label)?")
        case .normal(let from): Text(verbatim: "Leave \(from.isEmpty ? "the current mode" : from) and return to normal?")
        case nil: Text(verbatim: "")
        }
    }

    private func chooseNormal() {
        if current == "normal" { set("normal", confirm: false) } else { ask = .normal(from: current) }
    }

    private func chooseBypass() {
        ask = .bypass(duration)
    }

    private func set(_ mode: String, _ chosen: BypassDuration? = nil, confirm: Bool) {
        Task { await model.setMode(mode, duration: chosen, confirm: confirm) }
    }
}

struct NotificationSection: View {
    @Environment(PushRouter.self) private var push
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var status = "…"

    var body: some View {
        Section {
            LabeledContent("Notifications") { Text(verbatim: status).accessibilityIdentifier("notificationState") }
            if let problem = push.problem { Text(verbatim: problem).foregroundStyle(.orange) }
            Button("Notification settings") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
            }
            .accessibilityIdentifier("notificationSettings")
        } header: {
            Text("Notifications")
        } footer: {
            Text("Approvals notify this device. Alerts do not yet.")
        }
        .task(id: phase) { status = await Self.read() }
    }

    private static func read() async -> String {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized: "On"
        case .denied: "Off"
        case .notDetermined: "Not asked yet"
        default: "Limited"
        }
    }
}
