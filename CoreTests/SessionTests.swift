import CryptoKit
import Foundation
import Testing

private let utc = TimeZone(identifier: "UTC")!
private let at: Int64 = 1_795_683_900_000

private func note(_ id: String = "ab12cd34ef", at ms: Int64 = at, text: String = "Deploy failed", status: String = "verified",
                  pane: String = "w2:p1", read: Bool = false) -> BrokerAlert {
    BrokerAlert(id: id, at: ms, text: text, session: "p3r8d2ne", status: status, pane: pane, read: read)
}

private let options = SessionOptions(machines: ["", "norm"], agents: ["claude", "codex"], panes: [
    .init(machine: "", cwd: "/srv/web"), .init(machine: "", cwd: "/home/natevick/app"), .init(machine: "", cwd: "/home/natevick/app"),
    .init(machine: "", cwd: "/a"), .init(machine: "", cwd: "../no"), .init(machine: "", cwd: ""), .init(machine: "norm", cwd: "/home/norm/app"),
])

private func opened(_ alert: BrokerAlert = note(), at now: TimeInterval = 0) -> SessionFlow {
    var flow = SessionFlow()
    flow.open(alert, at: now)
    flow.draft?.fill(options)
    return flow
}

private func began() -> SessionFlow {
    var flow = opened()
    _ = flow.begin(at: 1, connected: true, options)
    return flow
}

private func ended(_ outcome: StartOutcome = StartOutcome(kind: .started, sentence: "Started.", session: "w7")) -> SessionFlow {
    var flow = began()
    flow.finish(outcome, at: 2)
    return flow
}

private let request = SessionRequest(alert: "a1", machine: "local", label: "alert-a1", cwd: "/srv", kind: "claude", prompt: "hi")

private func json(_ text: String) -> Data { Data(text.utf8) }

@Test func theMessageMatchesTheWeb() {
    #expect(SessionText.message(note(), in: utc) == "Norm alert ab12cd34ef (2026-11-26 09:05, caller: verified pane w2:p1):\n\nDeploy failed")
    for other in [note(status: "mismatch"), note(status: "unverified"), note(pane: "")] {
        #expect(SessionText.message(other, in: utc).contains("caller: unknown):"))
    }
    #expect(SessionText.message(note(at: 0), in: utc).hasPrefix("Norm alert ab12cd34ef (unknown time, "))
    #expect(SessionText.message(note(at: -1), in: utc).contains("(unknown time, "))
    #expect(SessionText.message(note(text: "a\r\nb\tc\u{1B}[31m\u{202E}d"), in: utc).hasSuffix("\n\na\nb\tc[31md"))
    #expect(SessionText.message(note(text: "  a\rb\u{2028}c  \n"), in: utc).hasSuffix("\n\na\nbc"))
    let long = SessionText.message(note(text: String(repeating: "é", count: 8000)), in: utc)
    #expect(long.unicodeScalars.count == 4000)
    #expect(long.hasPrefix("Norm alert ab12cd34ef") && long.hasSuffix("…"))
    let head = SessionText.message(note(text: ""), in: utc).unicodeScalars.count
    let fits = SessionText.message(note(text: String(repeating: "x", count: 4000 - head)), in: utc)
    #expect(fits.unicodeScalars.count == 4000 && fits.hasSuffix("x"))
    let over = SessionText.message(note(text: String(repeating: "x", count: 4001 - head)), in: utc)
    #expect(over.unicodeScalars.count == 4000 && over.hasSuffix("x…"))
    let faces = SessionText.message(note(text: String(repeating: "😀", count: 4001 - head)), in: utc)
    #expect(faces.unicodeScalars.count == 4000 && faces.hasSuffix("😀…"))
}

@Test func theLabelMatchesTheWeb() {
    #expect(SessionText.label(note("a\r\n\tb")) == "alert-a b")
    #expect(SessionText.label(note()) == "alert-ab12cd34ef")
    #expect(SessionText.label(note(String(repeating: "x", count: 80))).unicodeScalars.count == 48)
}

@Test func theLocalMachineIsSentAsLocal() {
    var draft = SessionDraft(note())
    draft.fill(options)
    #expect(draft.machine == "")
    #expect(draft.request(options)?.machine == "local")
    #expect(SessionOptions.title("") == "natevick (local)")
    draft.pick("norm", options)
    #expect(draft.request(options)?.machine == "norm")
    #expect(SessionOptions.title("norm") == "norm")
    draft.pick("evil", options)
    draft.typed = "/x"
    #expect(draft.request(options) == nil)
}

@Test func directoriesAreMostUsedFirst() {
    #expect(options.directories(on: "") == ["/home/natevick/app", "/a", "/srv/web"])
    #expect(options.directories(on: "norm") == ["/home/norm/app"])
    #expect(options.directories(on: "other").isEmpty)
    let many = SessionOptions(machines: [""], agents: ["claude"], panes: (0..<9).map { .init(machine: "", cwd: "/d\($0)") })
    #expect(many.directories(on: "") == (0..<6).map { "/d\($0)" })
}

@Test func changingTheMachineChoosesAgain() {
    var draft = SessionDraft(note())
    draft.fill(options)
    draft.listed = nil
    draft.typed = "/typed"
    draft.fill(options)
    #expect(draft.directory == "/typed")
    draft.pick("norm", options)
    #expect(draft.directory == "/home/norm/app" && draft.typed.isEmpty)
    draft.pick("", options)
    #expect(draft.directory == "/home/natevick/app")
    draft.pick("other", options)
    #expect(draft.listed == nil && draft.directory.isEmpty)
}

@Test func fieldsAreCheckedLikeTheServer() {
    for good in ["a", " a ", String(repeating: "é", count: 48), "a-b"] { #expect(SessionCheck.label(good) == nil, "\(good)") }
    for bad in ["", "  ", "-a", " -a", String(repeating: "x", count: 49), "a\u{7}b", "a\u{202E}b", "a\nb"] { #expect(SessionCheck.label(bad) != nil, "\(bad)") }
    for good in ["/", "/a/b", " /a ", "/a..b", "/" + String(repeating: "x", count: 255)] { #expect(SessionCheck.directory(good) == nil, "\(good)") }
    for bad in ["", "a", "~/a", "/a/../b", "/..", "/" + String(repeating: "x", count: 256), "/a\u{0}", "/a\u{2028}b"] {
        #expect(SessionCheck.directory(bad) != nil, "\(bad)")
    }
    for good in ["a", "a\nb\tc", "a\r\nb", String(repeating: "x", count: 4000)] { #expect(SessionCheck.message(good) == nil) }
    for bad in ["", " \n ", String(repeating: "x", count: 4001), "a\u{1B}b", "a\u{202E}b", "a\u{2029}b"] { #expect(SessionCheck.message(bad) != nil) }
    var draft = SessionDraft(note())
    draft.fill(options)
    draft.label = "-x"
    draft.message = " "
    #expect(draft.problems.count == 2)
    #expect(draft.request(options) == nil)
}

@Test func theBodyIsExact() async throws {
    var draft = SessionDraft(note())
    draft.fill(options)
    draft.label = " Fix it "
    draft.listed = nil
    draft.typed = " /srv/x "
    draft.message = "  hi\r\nthere \n"
    let made = try #require(draft.request(options))
    let transport = ScriptedTransport([.success((200, #"{"ok":true,"session":"w7"}"#))])
    #expect(await client(transport).startSession(made, with: SoftSigner()).kind == .started)
    let sent = try #require(transport.sent.first)
    #expect(sent.httpMethod == "POST")
    #expect(sent.url?.path() == "/api/device/session/new")
    #expect(sent.timeoutInterval == 200)
    let raw = try #require(sent.httpBody)
    let body = try JSONSerialization.jsonObject(with: raw) as? [String: String]
    #expect(body == ["alert": "ab12cd34ef", "machine": "local", "label": "Fix it", "cwd": "/srv/x", "kind": "claude", "prompt": "hi\nthere"])
    let show = ScriptedTransport([.success((200, #"{"ok":true,"result":"done"}"#))])
    _ = await client(show).showSession("w7", with: SoftSigner())
    #expect(show.sent[0].url?.path() == "/api/device/session/show")
    #expect(show.sent[0].timeoutInterval == 90)
    let shown = try #require(show.sent[0].httpBody)
    #expect(try JSONSerialization.jsonObject(with: shown) as? [String: String] == ["session": "w7"])
}

private let replies: [(Int, String)] = [(200, "{}"), (200, "<"), (201, "{}"), (400, "{}"), (401, "{}"), (401, #"{"code":"clock"}"#), (403, "{}"), (404, "{}"),
                                        (409, "{}"), (429, "{}"), (500, "{}"), (502, "{}"), (502, #"{"step":"agent","pane":"p"}"#), (503, "{}"), (504, "{}")]
private let failures: [URLError.Code] = [.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .badServerResponse]

@Test func aStartIsNeverSentTwice() async {
    for (status, body) in replies {
        let transport = ScriptedTransport([.success((status, body)), .success((200, #"{"ok":true}"#))])
        var quick = client(transport)
        quick.pause = { _ in }
        _ = await quick.startSession(request, with: SoftSigner())
        #expect(transport.sent.count == 1, "\(status) \(body)")
    }
    for code in failures {
        let transport = ScriptedTransport([.failure(URLError(code)), .success((200, #"{"ok":true}"#))])
        _ = await client(transport).startSession(request, with: SoftSigner())
        #expect(transport.sent.count == 1, "\(code)")
    }
}

@Test func onlyTheFullKeyStarts() async throws {
    let signers = softSigners()
    let transport = ScriptedTransport([.success((403, "{}"))])
    let outcome = await client(transport).startSession(request, with: signers.full)
    #expect(outcome == StartOutcome(kind: .notStarted, sentence: "The broker does not allow this from this device. Nothing was started."))
    let sent = transport.sent[0]
    let made = Message.request(origin: "https://broker.example.ts.net", device: try #require(sent.value(forHTTPHeaderField: "X-Broker-Device")),
                               method: "POST", target: "/api/device/session/new",
                               timeMs: try #require(Int64(sent.value(forHTTPHeaderField: "X-Broker-Time") ?? "")),
                               nonce: try #require(sent.value(forHTTPHeaderField: "X-Broker-Nonce")), body: try #require(sent.httpBody))
    let text = try #require(sent.value(forHTTPHeaderField: "X-Broker-Signature"))
    var padded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    padded += String(repeating: "=", count: (4 - padded.count % 4) % 4)
    let signature = try P256.Signing.ECDSASignature(derRepresentation: try #require(Data(base64Encoded: padded)))
    func verifies(_ signer: any DeviceSigner) throws -> Bool {
        try P256.Signing.PublicKey(x963Representation: signer.publicKey).isValidSignature(signature, for: made)
    }
    #expect(try verifies(signers.full))
    #expect(try !verifies(signers.read))
}

@Test func startOutcomes() {
    func check(_ status: Int, _ body: String, _ kind: StartOutcome.Kind, _ sentence: String, _ session: String = "") {
        #expect(StartOutcome.of(status: status, json(body)) == StartOutcome(kind: kind, sentence: sentence, session: session), "\(status) \(body)")
    }
    let maybe = "Not confirmed. It may have started. Look in Rex before trying again."
    check(200, #"{"ok":true,"session":"w7"}"#, .started, "Started.", "w7")
    check(200, #"{"ok":true,"session":""}"#, .started, "Started. Open it in Rex by name.")
    check(200, #"{"ok":true}"#, .started, "Started. Open it in Rex by name.")
    check(200, #"{"ok":false}"#, .unknown, maybe)
    check(200, "<html>", .unknown, maybe)
    check(400, #"{"error":"agent is not allowed"}"#, .notStarted, "The broker refused it: agent is not allowed. Nothing was started.")
    check(401, #"{"code":"clock"}"#, .unknown, "This device's clock is off, or the broker just restarted. " + maybe)
    check(401, "{}", .unknown, "The broker refused this device. " + maybe)
    check(403, "{}", .notStarted, "The broker does not allow this from this device. Nothing was started.")
    check(404, "{}", .unknown, maybe)
    check(409, "{}", .notStarted, "That alert is not listed now. Nothing was started.")
    check(429, "{}", .notStarted, "Too many new sessions. Wait and try again. Nothing was started.")
    check(500, "{}", .unknown, maybe)
    check(502, "{}", .unknown, maybe)
    check(502, "<html>", .unknown, maybe)
    check(502, #"{"step":"workspace","pane":"","error":"it broke"}"#, .partial, "it broke")
    check(502, #"{"step":"prompt","pane":"w7:p1","session":"w7","error":"not sent"}"#, .partial, "not sent", "w7")
    check(503, #"{"error":"terminals are not available"}"#, .notStarted, "The broker cannot start sessions now: terminals are not available. Nothing was started.")
    check(503, "<html>", .unknown, maybe)
    check(504, "{}", .unknown, maybe)
    #expect(StartOutcome.of(BrokerError.signing) == StartOutcome(kind: .notStarted, sentence: "Face ID did not finish. Nothing was started."))
    #expect(StartOutcome.of(BrokerError.notSent) == StartOutcome(kind: .notStarted, sentence: "Not sent. Check Tailscale. Nothing was started."))
    #expect(StartOutcome.of(BrokerError.uncertain) == StartOutcome(kind: .unknown, sentence: maybe))
}

@Test func aPartialStartKeepsItsSession() async {
    let transport = ScriptedTransport([.success((502, #"{"ok":false,"step":"prompt","pane":"w7:p1","session":"w7","error":"e"}"#))])
    var flow = began()
    flow.finish(await client(transport).startSession(request, with: SoftSigner()), at: 2)
    #expect(flow.session == "w7" && flow.canShow)
}

@Test func anUnknownStartOffersNoSecondStart() async {
    var outcomes: [StartOutcome] = []
    for code in failures where !SendFailure.neverLeft.contains(code) {
        outcomes.append(await client(ScriptedTransport([.failure(URLError(code))])).startSession(request, with: SoftSigner()))
    }
    outcomes += [StartOutcome.of(status: 401, json("{}")), StartOutcome.of(status: 500, json("{}")), StartOutcome.of(status: 502, json("{}"))]
    #expect(outcomes.count == 7)
    for outcome in outcomes {
        #expect(outcome.kind == .unknown)
        var flow = ended(outcome)
        #expect(flow.draft == nil)
        #expect(!flow.canStart(at: 99, connected: true, options))
        do {
            let got = flow.begin(at: 99, connected: true, options)
            #expect(got == nil)
        }
        #expect(flow.sent?.label == "alert-ab12cd34ef")
    }
    #expect(SendFailure.neverLeft == [.cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .serverCertificateUntrusted,
                                      .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot])
    for code in SendFailure.neverLeft {
        let outcome = await client(ScriptedTransport([.failure(URLError(code))])).startSession(request, with: SoftSigner())
        #expect(outcome.kind == .notStarted)
    }
    let edited = { () -> SessionFlow in
        var flow = opened()
        flow.draft?.message = "edited"
        _ = flow.begin(at: 1, connected: true, options)
        flow.finish(StartOutcome.of(BrokerError.signing), at: 2)
        return flow
    }()
    #expect(edited.stage == .form && edited.draft?.message == "edited" && edited.refusal == "Face ID did not finish. Nothing was started.")
    #expect(edited.canStart(at: 3, connected: true, options))
}

@Test func aStartNeedsTheFormToSettle() {
    var flow = opened(at: 10)
    #expect(!flow.canStart(at: 10.7, connected: true, options))
    #expect(flow.canStart(at: 10.8, connected: true, options))
    #expect(!flow.canStart(at: 10.8, connected: false, options))
    #expect(!flow.canStart(at: 10.8, connected: true, nil))
    #expect(!flow.canStart(at: 10.8, connected: true, SessionOptions(machines: [], agents: ["claude"], panes: [])))
    #expect(!flow.canStart(at: 10.8, connected: true, SessionOptions(machines: [""], agents: [], panes: [])))
    var late = SessionFlow()
    late.open(note(), at: 0)
    late.fill(SessionOptions(machines: [""], agents: [], panes: []), at: 1)
    #expect(late.draft?.filled == false)
    late.fill(options, at: 5)
    #expect(!late.canStart(at: 5.7, connected: true, options))
    #expect(late.canStart(at: 5.9, connected: true, options))
    late.draft?.pick("norm", options)
    late.fill(options, at: 7)
    #expect(late.draft?.machine == "norm")
    flow.active(at: 20)
    do {
        let got = flow.begin(at: 20.5, connected: true, options)
        #expect(got == nil)
    }
    flow.draft?.message = ""
    #expect(!flow.canStart(at: 30, connected: true, options))
}

@Test func oneStartAtATime() {
    var flow = opened()
    do {
        let got = flow.begin(at: 1, connected: true, options)
        #expect(got != nil)
    }
    do {
        let got = flow.begin(at: 5, connected: true, options)
        #expect(got == nil)
    }
    flow.close()
    #expect(flow.stage == .starting && !flow.shown)
    flow.open(note("other"), at: 6)
    #expect(flow.stage == .starting && flow.shown && flow.draft?.alert == "ab12cd34ef")
    flow.want("third")
    #expect(flow.stage == .starting && flow.shown && flow.wish == nil)
    flow.finish(StartOutcome(kind: .started, sentence: "Started.", session: "w7"), at: 7)
    flow.open(note("other"), at: 8)
    #expect(flow.session == "w7" && flow.sent?.label == "alert-ab12cd34ef")
    flow.want("third")
    #expect(flow.session == "w7")
    flow.tapped()
    #expect(flow.session == "w7" && !flow.shown)
    flow.close()
    #expect(flow.stage == .nothing)
    flow.open(note("other"), at: 9)
    #expect(flow.stage == .form && flow.draft?.alert == "other")
}

@Test func aFormIsNotReplacedWithoutATap() {
    var flow = SessionFlow()
    flow.want("late")
    flow.open(note("mine"), at: 1)
    #expect(flow.wish == nil)
    _ = flow.resolve("late", [note("late"), note("mine")], at: 2)
    #expect(flow.draft?.alert == "mine")
    flow.close()
    flow.want("first")
    flow.want("second")
    _ = flow.resolve("first", [note("first"), note("second")], at: 3)
    #expect(flow.stage == .nothing && flow.wish == "second")
    do {
        let got = flow.resolve("second", [note("second")], at: 4)
        #expect(got)
    }
    #expect(flow.draft?.alert == "second")
    flow.want("gone")
    #expect(flow.stage == .nothing)
    do {
        let got = flow.resolve("gone", [note("second")], at: 5)
        #expect(!got)
    }
    #expect(flow.stage == .nothing && flow.missed == "gone")
    flow.retry()
    #expect(flow.wish == "gone" && flow.missed == nil)
    flow.close()
    #expect(flow.wish == nil)
    flow.want("x")
    #expect(flow.ready(unlocked: false, connected: true) == nil)
    #expect(flow.ready(unlocked: true, connected: false) == nil)
    #expect(flow.ready(unlocked: true, connected: true) == "x")
    var open = opened()
    open.tapped()
    #expect(open.stage == .nothing && open.draft == nil)
}

@Test func aLockKeepsOnlyASentStart() {
    var form = opened()
    form.lock()
    #expect(form == SessionFlow())
    var wishing = SessionFlow()
    wishing.want("x")
    wishing.lock()
    #expect(wishing.wish == "x")
    wishing.unlocked()
    #expect(wishing.ready(unlocked: true, connected: true) == "x")
    var flow = began()
    flow.lock()
    #expect(flow.stage == .starting && flow.draft == nil && !flow.shown)
    do {
        let got = flow.begin(at: 50, connected: true, options)
        #expect(got == nil)
    }
    flow.unlocked()
    #expect(flow.shown)
    flow.finish(StartOutcome(kind: .started, sentence: "Started.", session: "w7"), at: 3)
    flow.lock()
    #expect(flow.session == "w7" && flow.sent?.label == "alert-ab12cd34ef")
    flow.unlocked()
    #expect(flow.shown)
    var unsigned = began()
    unsigned.lock()
    unsigned.finish(StartOutcome.of(BrokerError.signing), at: 3)
    #expect(unsigned.stage == .outcome(StartOutcome.of(BrokerError.signing)))
}

@Test func aMissingAlertIsConfirmedBeforeTheWishEnds() {
    var flow = SessionFlow()
    flow.want("gone")
    let steps: [(UInt64, TimeInterval)] = [(4, 10), (4, 14.9), (5, 15.5), (5, 20), (5, 20.5)]
    let answers = steps.map { flow.confirmed(rev: $0.0, at: $0.1) }
    #expect(answers == [false, false, false, false, true])
    flow.doubt()
    let doubted = flow.confirmed(rev: 5, at: 30)
    #expect(!doubted)
    flow.want("gone")
    let wanted = flow.confirmed(rev: 5, at: 40)
    #expect(!wanted)
    flow.lock()
    let locked = flow.confirmed(rev: 5, at: 50)
    #expect(!locked)
    #expect(flow.wish == "gone" && flow.missed == nil)
}

@Test func aHiddenRefusalIsShownAgainAsEdited() {
    func refused() -> SessionFlow {
        var flow = opened()
        flow.draft?.message = "edited"
        _ = flow.begin(at: 1, connected: true, options)
        flow.hide()
        flow.finish(StartOutcome.of(BrokerError.notSent), at: 2)
        return flow
    }
    let ways: [(inout SessionFlow) -> Void] = [{ $0.open(note("other"), at: 3) }, { $0.want("other") }, { $0.tapped(); $0.unlocked() }]
    for way in ways {
        var flow = refused()
        #expect(!flow.shown)
        way(&flow)
        #expect(flow.shown && flow.stage == .form && flow.wish == nil)
        #expect(flow.draft?.alert == "ab12cd34ef" && flow.draft?.message == "edited")
        #expect(flow.refusal == "Not sent. Check Tailscale. Nothing was started.")
    }
    var locked = refused()
    locked.lock()
    locked.unlocked()
    #expect(locked.shown && locked.draft == nil)
    #expect(locked.stage == .outcome(StartOutcome(kind: .notStarted, sentence: "Not sent. Check Tailscale. Nothing was started.")))
    var closed = refused()
    closed.unlocked()
    closed.close()
    #expect(closed.stage == .nothing && closed.refusal == nil)
    var late = began()
    late.finish(StartOutcome(kind: .unknown, sentence: StartOutcome.unconfirmed), at: 2)
    late.hide()
    #expect(late.stage == .outcome(StartOutcome(kind: .unknown, sentence: StartOutcome.unconfirmed)))
}

@Test func showAnswers() {
    func check(_ status: Int, _ body: String, _ sentence: String, done: Bool = false) {
        #expect(ShowAnswer.of(status: status, json(body)) == ShowAnswer(done: done, sentence: sentence), "\(status) \(body)")
    }
    let silent = "No answer. Rex may still open it."
    check(200, #"{"ok":true,"result":"done"}"#, "Rex has it.", done: true)
    check(200, #"{"ok":true}"#, silent)
    check(200, "<html>", silent)
    check(504, #"{"result":"no-client","error":"not here"}"#, "Rex is not connected there. not here.")
    check(504, #"{"result":"no-client"}"#, "Rex is not connected there.")
    check(502, #"{"result":"refused","error":"e"}"#, "Rex refused. e.")
    check(409, #"{"result":"ambiguous","error":"e"}"#, "More than one Rex. None was asked. e.")
    check(503, #"{"result":"unsupported","error":"e"}"#, "The broker cannot ask Rex. e.")
    check(503, #"{"result":"stopped","error":"e"}"#, "The broker stopped waiting. e.")
    check(504, #"{"result":"unknown","error":"e"}"#, silent)
    check(504, "{}", silent)
    check(409, "{}", silent)
    check(502, "<html>", silent)
    check(400, "{}", silent)
    check(500, "{}", silent)
    check(404, "{}", "Too old, or the broker restarted. Open it in Rex yourself.")
    check(429, #"{"code":"waiting"}"#, "Already asking Rex.")
    check(429, #"{"code":"limited"}"#, "Too many tries. Wait a minute.")
    check(429, "{}", "Try again in a moment.")
    check(503, #"{"error":"Rex is not in use here"}"#, "Rex is not in use on the broker.")
    check(401, #"{"code":"clock"}"#, "This device's clock is off, or the broker just restarted. Try again in a moment.")
    check(401, "{}", "The broker refused this device.")
    check(403, "{}", "The broker does not allow this from this device.")
    #expect(ShowAnswer.of(BrokerError.signing).sentence == "Nothing was asked.")
    #expect(ShowAnswer.of(BrokerError.notSent).sentence == "Not sent. Check Tailscale.")
    #expect(ShowAnswer.of(BrokerError.uncertain) == ShowAnswer(sentence: silent))
}

@Test func aShowIsNeverSentTwice() async {
    for (status, body) in replies {
        let transport = ScriptedTransport([.success((status, body)), .success((200, #"{"result":"done"}"#))])
        var quick = client(transport)
        quick.pause = { _ in }
        #expect(await !quick.showSession("w7", with: SoftSigner()).done)
        #expect(transport.sent.count == 1, "\(status) \(body)")
    }
    for code in failures {
        let transport = ScriptedTransport([.failure(URLError(code)), .success((200, #"{"result":"done"}"#))])
        let answer = await client(transport).showSession("w7", with: SoftSigner())
        #expect(answer.sentence == (SendFailure.neverLeft.contains(code) ? "Not sent. Check Tailscale." : "No answer. Rex may still open it."))
        #expect(transport.sent.count == 1, "\(code)")
    }
}

@Test func oneShowAtATime() {
    var flow = ended()
    do {
        let got = flow.beginShow()
        #expect(got == "w7")
    }
    do {
        let got = flow.beginShow()
        #expect(got == nil)
    }
    flow.asked("w7")
    #expect(flow.show == .asked)
    do {
        let got = flow.beginShow()
        #expect(got == nil)
    }
    flow.answer("w8", .silent)
    #expect(flow.show == .asked)
    flow.answer("w7", .silent)
    #expect(flow.show == .answered(.silent))
    do {
        let got = flow.beginShow()
        #expect(got == "w7")
    }
    var none = ended(StartOutcome(kind: .started, sentence: "Started."))
    do {
        let got = none.beginShow()
        #expect(got == nil)
    }
}

private actor Marks {
    var count = 0
    func add() { count += 1 }
}

@Test func aShowIsAskedOnlyAfterSigning() async {
    let marks = Marks()
    let transport = ScriptedTransport([.success((200, #"{"result":"done"}"#))])
    let refused = await client(transport).showSession("w7", with: FailingSigner()) { await marks.add() }
    #expect(refused.sentence == "Nothing was asked.")
    #expect(await marks.count == 0)
    #expect(transport.sent.isEmpty)
    #expect(await client(transport).showSession("w7", with: SoftSigner()) { await marks.add() }.done)
    #expect(await marks.count == 1)
    let start = await client(transport).startSession(request, with: FailingSigner()) { await marks.add() }
    #expect(start.kind == .notStarted)
    #expect(await marks.count == 1)
    var flow = ended()
    flow.asked("w7")
    #expect(flow.show == .idle)
    _ = flow.beginShow()
    #expect(flow.show == .asking)
}

@Test func aGroupedAlertOffersNoForm() {
    #expect(PushEvent(["t": "alert", "id": "a1", "n": 2])?.starts == .alerts)
    #expect(PushEvent(["t": "devicecode", "id": "a1"])?.starts == nil)
    #expect(PushEvent(["t": "approval", "id": "41"])?.starts == nil)
    #expect(PushEvent(["t": "alert-clear", "id": "a1"])?.starts == nil)
}

@Test func theStartActionOpensTheForm() {
    #expect(PushEvent(["t": "alert", "id": "62"])?.starts == .session("62"))
    #expect(PushEvent(["t": "alert", "id": "a1", "n": 1])?.starts == .session("a1"))
    #expect(PushEvent(["t": "alert", "id": "a1"])?.opens == .alerts)
    #expect(NotificationNames.start == "START_SESSION")
}
