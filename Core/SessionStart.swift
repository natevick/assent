import Foundation

struct SessionOptions: Decodable, Equatable, Sendable {
    struct Pane: Decodable, Equatable, Sendable {
        var machine: String
        var cwd: String

        init(machine: String, cwd: String) {
            self.machine = machine
            self.cwd = cwd
        }

        private enum Fields: String, CodingKey { case machine, cwd }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Fields.self)
            machine = try c.decodeIfPresent(String.self, forKey: .machine) ?? ""
            cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        }
    }

    static let most = 6

    var machines: [String]
    var agents: [String]
    var panes: [Pane]

    var usable: Bool { !machines.isEmpty && !agents.isEmpty }

    func directories(on machine: String) -> [String] {
        var counts: [String: Int] = [:]
        for pane in panes where pane.machine == machine && SessionCheck.directory(pane.cwd) == nil { counts[pane.cwd, default: 0] += 1 }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(Self.most).map(\.key)
    }

    static func title(_ machine: String) -> String { machine.isEmpty ? "natevick (local)" : machine }
}

enum SessionText {
    static let most = 4000
    static let labelMost = 48

    static func unsafe(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: true
        default: false
        }
    }

    static func newlines(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func kept(_ text: String, _ keep: (Unicode.Scalar) -> Bool) -> String {
        var out = String.UnicodeScalarView()
        out.append(contentsOf: text.unicodeScalars.filter(keep))
        return String(out)
    }

    private static func first(_ count: Int, of text: String) -> String {
        var out = String.UnicodeScalarView()
        out.append(contentsOf: text.unicodeScalars.prefix(max(0, count)))
        return String(out)
    }

    static func time(_ ms: Int64, in zone: TimeZone) -> String {
        guard ms > 0 else { return "unknown time" }
        let format = DateFormatter()
        format.calendar = Calendar(identifier: .gregorian)
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd HH:mm"
        return format.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    static func message(_ alert: BrokerAlert, in zone: TimeZone = .current) -> String {
        let caller = alert.status == "verified" && !alert.pane.isEmpty ? "verified pane \(alert.pane)" : "unknown"
        let head = "Norm alert \(alert.id) (\(time(alert.at, in: zone)), caller: \(caller)):\n\n"
        let text = trimmed(kept(newlines(alert.text)) { $0 == "\n" || $0 == "\t" || !unsafe($0) })
        let room = max(0, most - head.unicodeScalars.count)
        return head + (text.unicodeScalars.count > room ? first(room - 1, of: text) + "…" : text)
    }

    static func label(_ alert: BrokerAlert) -> String {
        let spaced = "alert-\(alert.id)".replacingOccurrences(of: "[\r\n\t]+", with: " ", options: .regularExpression)
        return first(labelMost, of: trimmed(kept(spaced) { !unsafe($0) }))
    }
}

enum SessionCheck {
    static func label(_ text: String) -> String? {
        let label = SessionText.trimmed(text)
        if label.isEmpty { return "Name the session." }
        if label.unicodeScalars.contains(where: SessionText.unsafe) { return "The name has a control character." }
        if label.unicodeScalars.count > SessionText.labelMost { return "The name is at most 48 characters." }
        if label.hasPrefix("-") { return "The name cannot start with -." }
        return nil
    }

    static func directory(_ text: String) -> String? {
        let cwd = SessionText.trimmed(text)
        if cwd.isEmpty { return "Pick a directory." }
        if cwd.unicodeScalars.contains(where: SessionText.unsafe) { return "The directory has a control character." }
        if !cwd.hasPrefix("/") { return "The directory must be an absolute path." }
        if cwd.unicodeScalars.count > 256 { return "The directory is at most 256 characters." }
        if cwd.split(separator: "/", omittingEmptySubsequences: false).contains("..") { return "The directory cannot contain a .. segment." }
        return nil
    }

    static func message(_ text: String) -> String? {
        let message = SessionText.trimmed(SessionText.newlines(text))
        if message.isEmpty { return "Write the message." }
        if message.unicodeScalars.count > SessionText.most { return "The message is at most 4000 characters." }
        if message.unicodeScalars.contains(where: { $0 != "\n" && $0 != "\t" && SessionText.unsafe($0) }) {
            return "The message has a control character."
        }
        return nil
    }
}

struct SessionRequest: Encodable, Equatable, Sendable {
    let alert: String
    let machine: String
    let label: String
    let cwd: String
    let kind: String
    let prompt: String
}

struct SessionDraft: Equatable, Sendable {
    let alert: String
    var machine = ""
    var listed: String?
    var typed = ""
    var kind = ""
    var label: String
    var message: String

    init(_ alert: BrokerAlert, in zone: TimeZone = .current) {
        self.alert = alert.id
        label = SessionText.label(alert)
        message = SessionText.message(alert, in: zone)
    }

    var directory: String { SessionText.trimmed(listed ?? typed) }

    var filled: Bool { !kind.isEmpty }

    mutating func fill(_ options: SessionOptions) {
        guard !filled, let machine = options.machines.first, let agent = options.agents.first else { return }
        kind = agent
        pick(machine, options)
    }

    mutating func pick(_ machine: String, _ options: SessionOptions) {
        self.machine = machine
        listed = options.directories(on: machine).first
        typed = ""
    }

    var problems: [String] {
        [SessionCheck.directory(directory), SessionCheck.label(label), SessionCheck.message(message)].compactMap { $0 }
    }

    func request(_ options: SessionOptions) -> SessionRequest? {
        guard problems.isEmpty, options.machines.contains(machine), options.agents.contains(kind) else { return nil }
        return SessionRequest(alert: alert, machine: machine.isEmpty ? "local" : machine, label: SessionText.trimmed(label),
                              cwd: directory, kind: kind, prompt: SessionText.trimmed(SessionText.newlines(message)))
    }
}

private struct SessionReply: Decodable {
    var ok: Bool?
    var error: String?
    var step: String?
    var code: String?
    var session: String?
    var result: String?

    static func read(_ data: Data) -> Self? { try? JSONDecoder().decode(Self.self, from: data) }
}

struct StartOutcome: Equatable, Sendable {
    enum Kind: Sendable { case started, partial, notStarted, unknown }

    var kind: Kind
    var sentence: String
    var session = ""

    static let unconfirmed = "Not confirmed. It may have started. Look in Rex before trying again."

    private static func none(_ why: String) -> Self { Self(kind: .notStarted, sentence: "\(why) Nothing was started.") }

    private static func unknown(_ why: String = "") -> Self {
        Self(kind: .unknown, sentence: why.isEmpty ? unconfirmed : "\(why) \(unconfirmed)")
    }

    static func of(status: Int, _ data: Data) -> Self {
        let reply = SessionReply.read(data)
        let error = reply?.error ?? ""
        let session = reply?.session ?? ""
        switch status {
        case 200:
            guard reply?.ok == true else { return unknown() }
            return Self(kind: .started, sentence: session.isEmpty ? "Started. Open it in Rex by name." : "Started.", session: session)
        case 400: return none(error.isEmpty ? "The broker refused it." : "The broker refused it: \(error).")
        case 401:
            return unknown(reply?.code == "clock" ? "This device's clock is off, or the broker just restarted." : "The broker refused this device.")
        case 403: return none("The broker does not allow this from this device.")
        case 409: return none("That alert is not listed now.")
        case 429: return none("Too many new sessions. Wait and try again.")
        case 502:
            guard reply?.step?.isEmpty == false else { return unknown() }
            return Self(kind: .partial, sentence: error.isEmpty ? "It started only in part." : error, session: session)
        case 503:
            return error.isEmpty ? unknown() : none("The broker cannot start sessions now: \(error).")
        default: return unknown()
        }
    }

    static func of(_ error: any Error) -> Self {
        switch error {
        case BrokerError.signing: none("Face ID did not finish.")
        case BrokerError.notSent: none("Not sent. Check Tailscale.")
        default: unknown()
        }
    }
}

struct ShowAnswer: Equatable, Sendable {
    var done = false
    var sentence: String

    static let asked = "Asked. Switch to Rex now."
    static let silent = Self(sentence: "No answer. Rex may still open it.")

    static func of(status: Int, _ data: Data) -> Self {
        let reply = SessionReply.read(data)
        func say(_ text: String) -> Self {
            Self(sentence: reply?.error.map { $0.isEmpty ? text : "\(text) \($0)." } ?? text)
        }
        switch (status, reply?.result ?? "") {
        case (200, "done"): return Self(done: true, sentence: "Rex has it.")
        case (_, "no-client"): return say("Rex is not connected there.")
        case (_, "refused"): return say("Rex refused.")
        case (_, "ambiguous"): return say("More than one Rex. None was asked.")
        case (_, "unsupported"): return say("The broker cannot ask Rex.")
        case (_, "stopped"): return say("The broker stopped waiting.")
        case (404, ""): return Self(sentence: "Too old, or the broker restarted. Open it in Rex yourself.")
        case (429, _):
            switch reply?.code {
            case "waiting": return Self(sentence: "Already asking Rex.")
            case "limited": return Self(sentence: "Too many tries. Wait a minute.")
            default: return Self(sentence: "Try again in a moment.")
            }
        case (503, ""): return Self(sentence: "Rex is not in use on the broker.")
        case (401, _) where reply?.code == "clock":
            return Self(sentence: "This device's clock is off, or the broker just restarted. Try again in a moment.")
        case (401, _): return Self(sentence: "The broker refused this device.")
        case (403, _): return Self(sentence: "The broker does not allow this from this device.")
        default: return silent
        }
    }

    static func of(_ error: any Error) -> Self {
        switch error {
        case BrokerError.signing: Self(sentence: "Nothing was asked.")
        case BrokerError.notSent: Self(sentence: "Not sent. Check Tailscale.")
        default: silent
        }
    }
}

struct SessionFlow: Equatable, Sendable {
    enum Show: Equatable, Sendable { case idle, asking, asked, answered(ShowAnswer) }

    enum Stage: Equatable, Sendable {
        case nothing
        case form
        case starting
        case outcome(StartOutcome)
    }

    struct Sent: Equatable, Sendable {
        let label: String
        let machine: String
    }

    private struct Absence: Equatable, Sendable {
        let rev: UInt64
        let since: TimeInterval
    }

    static let settle: TimeInterval = 0.8
    static let confirm: TimeInterval = 5

    private(set) var stage = Stage.nothing
    private(set) var show = Show.idle
    private(set) var sent: Sent?
    private(set) var refusal: String?
    private(set) var wish: String?
    private(set) var missed: String?
    private(set) var shown = false
    private var since: TimeInterval = 0
    private var absence: Absence?
    var draft: SessionDraft?

    private var busy: Bool {
        switch stage {
        case .starting, .outcome: true
        case .form: refusal != nil
        case .nothing: false
        }
    }

    mutating func open(_ alert: BrokerAlert, at now: TimeInterval) {
        wish = nil
        missed = nil
        shown = true
        guard !busy else { return }
        draft = SessionDraft(alert)
        refusal = nil
        since = now
        stage = .form
    }

    mutating func close() {
        wish = nil
        missed = nil
        shown = false
        if stage != .starting { reset() }
    }

    private mutating func reset() {
        stage = .nothing
        show = .idle
        sent = nil
        refusal = nil
        draft = nil
    }

    mutating func tapped() {
        wish = nil
        missed = nil
        shown = false
        if !busy { reset() }
    }

    mutating func hide() {
        shown = false
        if !busy { reset() }
    }

    mutating func want(_ id: String) {
        tapped()
        doubt()
        if busy { shown = true } else { wish = id }
    }

    mutating func retry() {
        guard let missed else { return }
        want(missed)
    }

    func ready(unlocked: Bool, connected: Bool) -> String? { unlocked && connected ? wish : nil }

    @discardableResult mutating func resolve(_ id: String, _ alerts: [BrokerAlert], at now: TimeInterval) -> Bool {
        guard wish == id, !busy else { return true }
        guard let alert = alerts.first(where: { $0.id == id }) else {
            wish = nil
            missed = id
            return false
        }
        open(alert, at: now)
        return true
    }

    mutating func doubt() { absence = nil }

    mutating func confirmed(rev: UInt64, at now: TimeInterval) -> Bool {
        guard let absence, absence.rev == rev else {
            absence = Absence(rev: rev, since: now)
            return false
        }
        return now - absence.since >= Self.confirm
    }

    mutating func lock() {
        missed = nil
        doubt()
        if stage == .form, let refusal { stage = .outcome(StartOutcome(kind: .notStarted, sentence: refusal)) }
        draft = nil
        shown = false
        if !busy { reset() }
    }

    mutating func unlocked() { if busy { shown = true } }

    mutating func fill(_ options: SessionOptions, at now: TimeInterval) {
        guard options.usable, draft?.filled == false else { return }
        draft?.fill(options)
        since = now
    }

    mutating func active(at now: TimeInterval) { since = now }

    func canStart(at now: TimeInterval, connected: Bool, _ options: SessionOptions?) -> Bool {
        guard stage == .form, connected, let options, options.usable, now - since >= Self.settle else { return false }
        return draft?.request(options) != nil
    }

    mutating func begin(at now: TimeInterval, connected: Bool, _ options: SessionOptions?) -> SessionRequest? {
        guard canStart(at: now, connected: connected, options), let options, let draft, let request = draft.request(options) else { return nil }
        stage = .starting
        show = .idle
        refusal = nil
        sent = Sent(label: request.label, machine: SessionOptions.title(draft.machine))
        return request
    }

    mutating func finish(_ outcome: StartOutcome, at now: TimeInterval) {
        guard stage == .starting else { return }
        if outcome.kind == .notStarted, draft != nil {
            stage = .form
            refusal = outcome.sentence
            since = now
            return
        }
        draft = nil
        stage = .outcome(outcome)
    }

    var session: String? {
        guard case .outcome(let outcome) = stage, !outcome.session.isEmpty else { return nil }
        return outcome.session
    }

    var canShow: Bool {
        switch show {
        case .idle, .answered: session != nil
        case .asking, .asked: false
        }
    }

    mutating func beginShow() -> String? {
        guard canShow, let session else { return nil }
        show = .asking
        return session
    }

    mutating func asked(_ session: String) {
        if show == .asking, session == self.session { show = .asked }
    }

    mutating func answer(_ session: String, _ answer: ShowAnswer) {
        if session == self.session, show == .asking || show == .asked { show = .answered(answer) }
    }
}
