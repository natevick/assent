import SwiftUI

enum BrokerTab: Hashable { case approvals, activity, settings }

struct BrokerView: View {
    let enroll: EnrollModel
    let enrollment: Enrollment
    @State private var model: BrokerModel
    @State private var showingDevice = false
    @State private var tab = BrokerTab.approvals
    @State private var filter = ActivityFilter.all
    @Environment(PushRouter.self) private var push
    @Environment(\.scenePhase) private var phase

    init(enroll: EnrollModel, enrollment: Enrollment) {
        self.enroll = enroll
        self.enrollment = enrollment
        _model = State(initialValue: BrokerModel(enrollment: enrollment))
    }

    var body: some View {
        Group {
            if model.unlocked {
                VStack(spacing: 0) {
                    ConnectionBar(model: model)
                    tabs
                }
            } else {
                NavigationStack {
                    LockedView(model: model)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("This device", systemImage: "iphone") { showingDevice = true }.accessibilityIdentifier("thisDevice")
                            }
                        }
                }
            }
        }
        .sheet(isPresented: $showingDevice) {
            NavigationStack { EnrolledView(model: enroll, enrollment: enrollment, onForget: forget) }
        }
        .sheet(isPresented: Binding(get: { model.hasSession && model.flow.shown && model.flow.stage != .nothing },
                                    set: { _ in })) {
            SessionSheet(model: model)
        }
        .overlay {
            if phase != .active, !model.authenticating { Rectangle().fill(.background).ignoresSafeArea() }
        }
        .onChange(of: phase, initial: true) { _, now in
            switch now {
            case .active: model.arrive(justEnrolled: !enroll.host.isEmpty)
            case .background: model.leave()
            default: model.rest()
            }
        }
        .onChange(of: phase) { _, now in
            switch now {
            case .active:
                model.connect()
                model.touch()
                Task { await push.sync() }
            case .background: model.disconnect()
            default: break
            }
        }
        .onChange(of: push.wanted, initial: true) { _, now in openWanted(now) }
        .onChange(of: tab) { model.touch() }
        .onChange(of: model.unlocked) { _, unlocked in
            if unlocked { showingDevice = false } else { tab = .approvals }
        }
        .onChange(of: model.hasSession) { _, ready in
            guard ready else { return }
            openWanted(push.wanted)
            if model.flow.wish != nil { (filter, tab) = (.alerts, .activity) }
        }
        .task { await push.start() }
        .onDisappear { if !model.unlocked { model.disconnect() } }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            Tab("Approvals", systemImage: "checkmark.shield", value: .approvals) {
                NavigationStack {
                    if model.hasSession { ApprovalsView(model: model) } else { Color.clear.navigationTitle("Approvals") }
                }
            }
            Tab("Activity", systemImage: "list.bullet.rectangle", value: .activity) {
                NavigationStack {
                    if model.hasSession { ActivityView(model: model, filter: $filter) } else { Color.clear.navigationTitle("Activity") }
                }
            }
            .badge(model.state?.badge ?? 0)
            Tab("Settings", systemImage: "gearshape", value: .settings) {
                NavigationStack { SettingsView(model: model, enroll: enroll, enrollment: enrollment, onForget: forget) }
            }
        }
    }

    private func openWanted(_ wanted: PushTarget?) {
        guard model.unlocked else { return }
        guard model.hasSession else { return }
        switch wanted {
        case .approval: tab = .approvals
        case .alerts, .session:
            push.wanted = nil
            filter = .alerts
            tab = .activity
        case nil: return
        }
        if case .session(let id) = wanted { model.wantSession(id) } else { model.flow.tapped() }
    }

    private func forget() {
        model.lock()
        push.forget()
    }
}

struct LockedView: View {
    let model: BrokerModel

    var body: some View {
        ContentUnavailableView {
            Label("Locked", systemImage: "lock")
        } description: {
            if let problem = model.problem {
                Text(verbatim: problem).foregroundStyle(.red).accessibilityIdentifier("problem")
            } else if let why = model.lockedWhy {
                Text(verbatim: why).accessibilityIdentifier("lockedWhy")
            }
        } actions: {
            Button("Use Face ID") { Task { await model.unlock() } }
                .buttonStyle(.borderedProminent)
                .disabled(model.authenticating)
                .accessibilityIdentifier("unlock")
        }
    }
}

struct ConnectionBar: View {
    let model: BrokerModel

    var body: some View {
        switch model.connection {
        case .idle: EmptyView()
        case .tailnet: bar("Connecting to Tailscale…", failed: false)
        case .gaveUp(.unknownNode): adding
        case .connecting(let failure): bar(["Connecting to the broker…", failure?.sentence].compactMap(\.self).joined(separator: " "), failed: false)
        case .gaveUp(let failure): bar(failure.sentence, failed: true)
        }
    }

    @ViewBuilder private var adding: some View {
        switch model.adder.phase {
        case .idle, .stopped:
            HStack {
                VStack(alignment: .leading) {
                    Text(verbatim: UnlockFailure.unknownNode.sentence).accessibilityIdentifier("connection")
                    if case .stopped(let why) = model.adder.phase { Text(verbatim: why).foregroundStyle(.red).accessibilityIdentifier("addProblem") }
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Add this connection") { Task { await model.addConnection() } }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("addConnection")
            }
            .padding()
            .background(.bar)
        case .asking: bar("Asking the broker…", failed: false)
        case .waiting(let expires):
            bar([ConnectionAdder.waitingSentence, expires.map { "Expires \($0.formatted(date: .omitted, time: .shortened))." }].compactMap(\.self).joined(separator: " "), failed: false)
        case .added: bar(ConnectionAdder.addedSentence, failed: false)
        }
    }

    private func bar(_ sentence: String, failed: Bool) -> some View {
        HStack {
            if !failed { ProgressView() }
            Text(verbatim: sentence)
                .font(.callout)
                .foregroundStyle(failed ? Color.red : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("connection")
            if failed {
                Button("Try again") { Task { await model.unlock() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.authenticating)
                    .accessibilityIdentifier("tryAgain")
            }
        }
        .padding()
        .background(.bar)
    }
}

struct ApprovalsView: View {
    let model: BrokerModel
    @Environment(PushRouter.self) private var push
    @State private var opened: PendingRequest?

    var body: some View {
        List {
            if !model.live || model.state?.connected != true { StatusRow(model: model) }
            ModeRow(model: model)
            if let problem = push.problem { Text(verbatim: problem).foregroundStyle(.orange) }
            if let missed = model.missedDecision { Text(verbatim: missed).foregroundStyle(.red).accessibilityIdentifier("missedDecision") }
            if let result = model.result { Text(verbatim: result).foregroundStyle(.green).accessibilityIdentifier("result") }
            ForEach(model.state?.pending ?? []) { request in
                NavigationLink(value: request) {
                    RequestRow(model: model, request: request)
                }
                .accessibilityIdentifier("request-\(request.id)")
            }
        }
        .overlay {
            if model.live, model.state?.connected == true, model.state?.pending.isEmpty == true, model.result == nil, model.missedDecision == nil {
                ContentUnavailableView("Nothing waiting", systemImage: "checkmark.circle")
            }
        }
        .navigationDestination(for: PendingRequest.self) { RequestView(model: model, shown: $0) }
        .navigationDestination(item: $opened) { RequestView(model: model, shown: $0) }
        .onChange(of: push.wanted, initial: true) { openWanted() }
        .onChange(of: model.state?.pending.map(\.id)) { openWanted() }
        .onChange(of: model.live) { openWanted() }
        .navigationTitle("Approvals")
    }
}

extension ApprovalsView {
    private func openWanted() {
        guard case .approval(let id) = push.wanted, model.live, let state = model.state else { return }
        push.wanted = nil
        opened = state.pending.first { $0.id == id }
    }
}

struct StatusRow: View {
    let model: BrokerModel

    var body: some View {
        if model.hasSession {
            if model.live {
                Label("The broker is down", systemImage: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("status")
            } else {
                Label {
                    Text("Reconnecting…")
                } icon: {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .symbolEffect(.variableColor.iterative.reversing, options: .repeating)
                        .foregroundStyle(.tint)
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("Not live, reconnecting")
                .accessibilityIdentifier("status")
            }
        }
    }
}

struct RequestRow: View {
    let model: BrokerModel
    let request: PendingRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: "#\(request.id)").bold()
                if request.root { Text("ROOT").bold().foregroundStyle(.red) }
                if request.kind != "command" { Text(verbatim: request.kind).foregroundStyle(.orange) }
                Spacer()
                Countdown(model: model, request: request)
            }
            .font(.caption)
            Text(verbatim: request.command).font(.callout.monospaced()).lineLimit(3)
            if let session = request.session, !session.name.isEmpty {
                Text(verbatim: "\(session.name) (claimed)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

struct Countdown: View {
    let model: BrokerModel
    let request: PendingRequest

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = model.secondsLeft(request, at: context.date)
            Text(verbatim: left > 0 ? String(format: "%d:%02d", left / 60, left % 60) : "expired")
                .monospacedDigit()
                .fixedSize()
                .foregroundStyle(left > 30 ? Color.secondary : .red)
        }
    }
}

struct RequestView: View {
    let model: BrokerModel
    let shown: PendingRequest
    @State private var settled = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    private static let settle = Duration.milliseconds(800)

    private var trusted: Bool { model.live && model.state?.connected == true }
    private var unchanged: Bool { model.current(shown.id)?.fingerprint == shown.fingerprint }

    var body: some View {
        Group {
            if model.unlocked { request } else { LockedView(model: model) }
        }
        .onChange(of: model.unlocked) { _, unlocked in
            if !unlocked { dismiss() }
        }
    }

    private var request: some View {
        List {
            if let notice { Text(verbatim: notice).foregroundStyle(.orange).accessibilityIdentifier("notice") }
            if let problem = model.problem { Text(verbatim: problem).foregroundStyle(.red).accessibilityIdentifier("problem") }
            Section {
                Text(verbatim: shown.command)
                    .font(.body.monospaced())
                    .foregroundStyle(shown.root ? .red : .primary)
                    .accessibilityIdentifier("commandText")
            } header: {
                Text(verbatim: shown.root ? "Runs as root" : shown.kind)
            }
            Section("Access") {
                field("Credentials", shown.creds.isEmpty ? "none" : shown.creds.joined(separator: "\n"))
                field("1Password", shown.profile)
                if let aws = shown.aws {
                    field("AWS", [aws.profile, aws.account, aws.role, aws.sts ? "STS minted" : ""].filter { !$0.isEmpty }.joined(separator: "\n"))
                }
                field("Context", shown.context)
            }
            if !shown.details.isEmpty {
                Section("Details") { Text(verbatim: shown.details).font(.callout.monospaced()) }
            }
            Section("Where") {
                field("Directory", shown.cwd)
                field("Session, checked by the broker", shown.session.map { $0.id.isEmpty ? $0.status : "\($0.id): \($0.status)" } ?? "none")
            }
            Section("Claimed by the requester") {
                field("Reason", shown.reason)
                if let session = shown.session {
                    field("Session name", session.name)
                    field("Claims to be", session.claims)
                    field("Pane", session.pane)
                }
            }
        }
        .navigationTitle(Text(verbatim: "#\(shown.id)"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Countdown(model: model, request: shown).padding(.horizontal, 8) } }
        .safeAreaInset(edge: .bottom) { buttons }
        .task(id: SettleKey(trusted: trusted, unchanged: unchanged, active: phase == .active)) { await rearm() }
        .onAppear { model.clearProblem(); model.touch() }
        .onDisappear { model.clearProblem() }
    }

    private struct SettleKey: Equatable {
        let trusted, unchanged, active: Bool
    }

    private var notice: String? {
        if !trusted { return "Not live. Deciding is off until the connection is back." }
        guard let now = model.current(shown.id) else { return DeviceRequest.notListed }
        return now.fingerprint == shown.fingerprint ? nil : "This request changed. Go back and open it again."
    }

    private var buttons: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let able = settled && trusted && unchanged && model.deciding == nil && model.secondsLeft(shown, at: context.date) > 0
            HStack {
                Button(role: .destructive) { decide(.deny) } label: { Text("Deny").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("deny")
                Button { decide(.approve) } label: { Text("Approve").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("approve")
            }
            .controlSize(.large)
            .disabled(!able)
            .padding()
            .background(.bar)
        }
    }

    @ViewBuilder private func field(_ name: String, _ value: String) -> some View {
        if !value.isEmpty {
            VStack(alignment: .leading) {
                Text(verbatim: name).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: value).font(.callout.monospaced())
            }
        }
    }

    private func rearm() async {
        settled = false
        guard trusted, unchanged, phase == .active else { return }
        try? await Task.sleep(for: Self.settle)
        if !Task.isCancelled { settled = true }
    }

    private func decide(_ decision: Decision) {
        Task { if await model.decide(shown, decision) { dismiss() } }
    }
}
