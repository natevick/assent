import SwiftUI

struct SessionSheet: View {
    @Bindable var model: BrokerModel
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            Group {
                switch model.unlocked ? model.flow.stage : .nothing {
                case .nothing: Color.clear
                case .form: SessionForm(model: model)
                case .starting: SessionProgress(model: model)
                case .outcome(let outcome): SessionResult(model: model, outcome: outcome)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if model.flow.stage == .starting {
                        Button("Hide") { model.flow.hide() }.accessibilityIdentifier("sessionHide")
                    } else {
                        Button("Close") { model.flow.close() }.accessibilityIdentifier("sessionClose")
                    }
                }
            }
        }
        .interactiveDismissDisabled()
        .overlay {
            if phase != .active, !model.signingSession { Rectangle().fill(.background).ignoresSafeArea() }
        }
        .onChange(of: phase) { _, now in
            if now == .active { model.flow.active(at: model.uptime) }
        }
    }
}

struct SessionForm: View {
    @Bindable var model: BrokerModel
    private static let other = "\u{0}"

    var body: some View {
        Form {
            if let refusal = model.flow.refusal {
                Text(verbatim: refusal).foregroundStyle(.red).accessibilityIdentifier("sessionRefusal")
            }
            if let options = model.options, options.usable, let draft = model.flow.draft, draft.filled {
                fields(options, draft)
            } else {
                Section {
                    Text(verbatim: model.optionsProblem ?? (model.options?.usable == false ? "The broker lists no machine or agent to start on." : "Loading…"))
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("sessionOptions")
                    Button("Try again") { Task { await model.loadOptions() } }.accessibilityIdentifier("sessionTryAgain")
                }
            }
        }
        .navigationTitle("Start session")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) { startBar }
        .task { if model.flow.draft?.filled == false { await model.loadOptions() } }
        .onAppear { model.flow.active(at: model.uptime) }
        .onChange(of: model.usable) { model.flow.active(at: model.uptime) }
    }

    private func set(_ change: (inout SessionDraft) -> Void) {
        guard var draft = model.flow.draft else { return }
        change(&draft)
        model.flow.draft = draft
    }

    @ViewBuilder private func fields(_ options: SessionOptions, _ draft: SessionDraft) -> some View {
        Section {
            plain(TextEditor(text: field(\.message)))
                .font(.callout.monospaced())
                .frame(height: 180)
                .accessibilityIdentifier("sessionMessage")
        } header: {
            Text("First message")
        } footer: {
            Text("Written by Norm from data it does not control. Read it before you start.")
        }
        Section("Where") {
            Picker("Machine", selection: Binding(get: { draft.machine }, set: { new in set { $0.pick(new, options) } })) {
                ForEach(options.machines, id: \.self) { Text(verbatim: SessionOptions.title($0)).tag($0) }
            }
            .accessibilityIdentifier("sessionMachine")
            Picker("Directory", selection: Binding(get: { draft.listed ?? Self.other }, set: { new in set { $0.listed = new == Self.other ? nil : new } })) {
                ForEach(options.directories(on: draft.machine), id: \.self) { Text(verbatim: $0).tag($0) }
                Text("Other").tag(Self.other)
            }
            .accessibilityIdentifier("sessionDirectory")
            if draft.listed == nil {
                plain(TextField("Directory", text: field(\.typed)))
                    .accessibilityIdentifier("sessionTyped")
            }
            Picker("Agent", selection: field(\.kind)) {
                ForEach(options.agents, id: \.self) { Text(verbatim: $0).tag($0) }
            }
            plain(TextField("Name", text: field(\.label)))
                .accessibilityIdentifier("sessionName")
        }
    }

    private func field(_ path: WritableKeyPath<SessionDraft, String>) -> Binding<String> {
        Binding(get: { model.flow.draft?[keyPath: path] ?? "" }, set: { new in set { $0[keyPath: path] = new } })
    }

    private func plain(_ field: some View) -> some View {
        field.autocorrectionDisabled().textInputAutocapitalization(.never)
    }

    private var startBar: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            VStack(alignment: .leading, spacing: 6) {
                if let draft = model.flow.draft, model.options?.usable == true, draft.filled {
                    Text(verbatim: "\(SessionOptions.title(draft.machine)) · \(draft.directory)")
                        .font(.caption.monospaced())
                        .accessibilityIdentifier("sessionWhere")
                    ForEach(draft.problems, id: \.self) {
                        Text(verbatim: $0).font(.caption).foregroundStyle(.red).accessibilityIdentifier("sessionProblem")
                    }
                }
                if !model.usable { Text("Not live.").font(.caption).foregroundStyle(.orange) }
                Button { Task { await model.startSession() } } label: { Text("Start").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!model.flow.canStart(at: model.uptime, connected: model.usable, model.options))
                    .accessibilityIdentifier("sessionStart")
            }
            .padding()
            .background(.bar)
        }
    }
}

struct SessionProgress: View {
    let model: BrokerModel

    var body: some View {
        ContentUnavailableView {
            Label("Starting", systemImage: "hourglass")
        } description: {
            SessionNames(model: model)
            Text("This can take up to three minutes. It keeps going if you hide this.")
        }
    }
}

struct SessionNames: View {
    let model: BrokerModel

    var body: some View {
        if let sent = model.flow.sent {
            Text(verbatim: sent.label).font(.body.monospaced()).accessibilityIdentifier("sessionSentName")
            Text(verbatim: sent.machine).font(.caption)
        }
    }
}

struct SessionResult: View {
    let model: BrokerModel
    let outcome: StartOutcome

    var body: some View {
        Form {
            Section {
                Text(verbatim: outcome.sentence)
                    .foregroundStyle(outcome.kind == .started ? Color.green : .orange)
                    .accessibilityIdentifier("sessionOutcome")
                SessionNames(model: model)
                if !outcome.session.isEmpty {
                    LabeledContent("Session") { Text(verbatim: outcome.session).monospaced().accessibilityIdentifier("sessionID") }
                }
            }
            if !outcome.session.isEmpty {
                Section {
                    Button("Show in Rex") { Task { await model.showSession() } }
                        .disabled(!model.flow.canShow)
                        .accessibilityIdentifier("sessionShow")
                    if let said { Text(verbatim: said).accessibilityIdentifier("sessionShown") }
                }
            }
        }
        .navigationTitle("Session")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var said: String? {
        switch model.flow.show {
        case .idle, .asking: nil
        case .asked: ShowAnswer.asked
        case .answered(let answer): answer.sentence
        }
    }
}
