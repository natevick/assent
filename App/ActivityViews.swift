import SwiftUI

struct ActivityView: View {
    let model: BrokerModel
    @Binding var filter: ActivityFilter
    @State private var query = ""

    var body: some View {
        List {
            Section { filters }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            if !model.usable { StatusRow(model: model) }
            if filter == .alerts { AlertsSections(model: model) } else { rows }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search command, session, grant")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle("Activity")
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(ActivityFilter.allCases) { item in
                    Button { filter = item } label: { Text(verbatim: label(item)) }
                        .buttonStyle(.bordered)
                        .tint(item == filter ? Color.accentColor : .secondary)
                        .accessibilityAddTraits(item == filter ? .isSelected : [])
                        .accessibilityIdentifier("filter-\(item.rawValue)")
                }
            }
            .padding(.horizontal)
        }
    }

    private func label(_ item: ActivityFilter) -> String {
        let count = model.state?.badge ?? 0
        return item == .alerts && count > 0 ? "\(item.label) · \(count)" : item.label
    }

    @ViewBuilder private var rows: some View {
        if let entries = model.state?.activity {
            let shown = ActivityRow.newestFirst(entries, filter, query)
            if shown.isEmpty { Text("No activity.").foregroundStyle(.secondary) }
            ForEach(shown) { ActivityRowView(model: model, entry: $0.entry) }
        } else if model.state != nil {
            Text("Activity could not be read. The app may need an update.").foregroundStyle(.orange)
        } else {
            Text("Loading…").foregroundStyle(.secondary)
        }
    }
}

struct ActivityRowView: View {
    let model: BrokerModel
    let entry: ActivityEntry
    @State private var expanded = false

    var body: some View {
        if entry.raw.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
                    Text(verbatim: entry.command).font(.callout.monospaced()).lineLimit(expanded ? nil : 2)
                    Spacer()
                    TimelineView(.everyMinute) { context in
                        Text(verbatim: Age.text(Age.date(entry.timestamp), at: model.serverDate(context.date)))
                            .font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                }
                if !entry.decision.isEmpty { Text(verbatim: entry.decision).font(.caption).foregroundStyle(tint) }
                if !entry.session.isEmpty {
                    SessionLabel(name: entry.session, status: entry.sessionStatus)
                }
                if !entry.tail.isEmpty { Text(verbatim: entry.tail).font(.caption).foregroundStyle(entry.failed ? Color.red : .secondary) }
            }
            .contentShape(Rectangle())
            .onTapGesture { expanded.toggle() }
        } else {
            Text(verbatim: entry.raw).font(.caption.monospaced()).foregroundStyle(.secondary)
        }
    }

    private var symbol: String {
        switch entry.tone {
        case "pass": "checkmark.circle"
        case "fail": "xmark.circle"
        case "phos": "diamond"
        default: "circle"
        }
    }

    private var tint: Color {
        switch entry.tone {
        case "pass": .green
        case "fail": .red
        case "phos": .blue
        default: .secondary
        }
    }
}

struct SessionLabel: View {
    let name: String
    let status: String

    var body: some View {
        Text(verbatim: "\(name) · \(status.isEmpty ? "unverified" : status)")
            .font(.caption)
            .foregroundStyle(status == "verified" ? Color.green : status == "mismatch" ? .red : .orange)
    }
}

struct AlertsSections: View {
    let model: BrokerModel

    var body: some View {
        Group {
            if let codes = model.state?.deviceCodes, !codes.isEmpty {
                Section("AWS device codes") { ForEach(codes) { DeviceCodeRow(model: model, code: $0) } }
            }
            Section {
                if let problem = model.alertsSentence {
                    Text(verbatim: problem).foregroundStyle(.red).accessibilityIdentifier("alertsProblem")
                    Button("Try again") { Task { await model.tryAlertsAgain() } }
                }
                if let alerts = model.alerts {
                    if alerts.isEmpty { Text("No alerts.").foregroundStyle(.secondary) }
                    ForEach(alerts) { AlertRow(model: model, alert: $0) }
                } else if model.alertsSentence == nil {
                    Text("Loading alerts…").foregroundStyle(.secondary)
                }
            } header: {
                Text("Alerts")
            } footer: {
                Text("Written by Norm from data it does not control. Shown as plain text.")
            }
        }
    }
}

struct AlertRow: View {
    let model: BrokerModel
    let alert: BrokerAlert

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("FROM NORM").font(.caption.bold())
                SessionLabel(name: alert.caller, status: alert.status)
                Spacer()
                TimelineView(.everyMinute) { context in
                    Text(verbatim: alert.at > 0 ? Age.text(Date(timeIntervalSince1970: Double(alert.at) / 1000), at: model.serverDate(context.date)) : "")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(verbatim: alert.text).accessibilityIdentifier("alert-\(alert.id)")
            Button("Start session") { model.openSession(alert) }
                .buttonStyle(.bordered)
                .disabled(!model.usable)
                .accessibilityIdentifier("start-\(alert.id)")
            if alert.read {
                Text("Read").font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("read-\(alert.id)")
            } else {
                Button("Dismiss") { Task { await model.dismiss(alert) } }
                    .buttonStyle(.bordered)
                    .disabled(!model.usable || model.dismissing.contains(alert.id))
                    .accessibilityIdentifier("dismiss-\(alert.id)")
            }
        }
        .opacity(alert.read ? 0.6 : 1)
    }
}

struct DeviceCodeRow: View {
    let model: BrokerModel
    let code: DeviceCode

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(verbatim: code.session).font(.caption.bold())
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(verbatim: code.expiry(at: model.serverDate(context.date))).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(verbatim: code.code).font(.title.monospaced().bold()).textSelection(.enabled).accessibilityIdentifier("code-\(code.id)")
            if let url = code.safeURL {
                Link(destination: url) { Text(verbatim: code.url) }.accessibilityIdentifier("codeLink-\(code.id)")
            } else {
                Text(verbatim: code.url).font(.callout.monospaced()).accessibilityIdentifier("codeText-\(code.id)")
            }
        }
    }
}
