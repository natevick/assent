import Foundation
import Testing

private let stateBase = #""connected":true,"serverNow":1000,"pending":[],"mode":{"mode":"normal","expiresAt":null},"notice":"""#

private func state(_ extra: String) throws -> BrokerState {
    try JSONDecoder().decode(BrokerState.self, from: Data("{\(stateBase)\(extra)}".utf8))
}

private func entry(_ json: String) throws -> ActivityEntry { try JSONDecoder().decode(ActivityEntry.self, from: Data(json.utf8)) }

private func code(_ url: String, link: Bool = true) -> DeviceCode {
    DeviceCode(id: "c", session: "s", url: url, link: link, code: "A", expiresAt: 10_000)
}

@Test func aBadSectionNeverBlindsPending() throws {
    let bad = try state(#","activity":[{"command":7}],"alerts":"x","deviceCodes":{}"#)
    #expect(bad.connected)
    #expect(bad.activity == nil)
    #expect(bad.alerts == nil)
    #expect(bad.deviceCodes == nil)
    #expect(bad.badge == 0)
}

@Test func theBadgeCountsUnreadAlertsAndDeviceCodes() throws {
    let got = try state(#","activity":[],"alerts":{"total":5,"unread":2,"rev":9},"deviceCodes":[{"id":"c","session":"s","url":"u","link":false,"code":"A","expiresAt":1}]"#)
    #expect(got.badge == 3)
    #expect(got.activity == [])
}

@Test(arguments: [
    ("allow", [ActivityFilter.all, .allowed]), ("approved", [.all, .allowed]), ("deny", [.all, .denied]), ("denied", [.all, .denied]),
    ("lockdown", [.all, .denied]), ("grant-issued", [.all, .grants]), ("timeout", [.all, .timeouts]), ("", [.all]), ("other", [.all]),
])
func eachKindShowsUnderItsFilters(_ kind: String, _ want: [ActivityFilter]) throws {
    let row = try entry(#"{"kind":"\#(kind)"}"#)
    #expect(ActivityFilter.allCases.filter { $0.includes(row) } == want)
}

@Test func searchLooksAtEveryFieldAndIgnoresCase() throws {
    let row = try entry(#"{"command":"git Fetch","decision":"Allowed","session":"norm","sessionId":"s-9","grantId":"abcd"}"#)
    for query in ["", "  ", "fetch", " ALLOWED ", "norm", "S-9", "ABcd"] { #expect(row.matches(query), "\(query)") }
    #expect(!row.matches("push"))
    #expect(try entry(#"{"raw":"odd line"}"#).matches("ODD"))
}

@Test func rowsAreNewestFirstWithDistinctIds() throws {
    let same = try entry(#"{"command":"a","kind":"allow"}"#)
    let last = try entry(#"{"command":"b","kind":"allow"}"#)
    let rows = ActivityRow.newestFirst([same, same, last], .allowed, "")
    #expect(rows.map(\.entry.command) == ["b", "a", "a"])
    #expect(Set(rows.map(\.id)).count == 3)
    #expect(ActivityRow.newestFirst([same, last], .all, "b").map(\.entry.command) == ["b"])
}

@Test(arguments: ["https://device.sso.us-east-1.amazonaws.com/?c=1", "https://my-sso.awsapps.com/start", "https://acme.signin.aws/x"])
func awsCodePagesLink(_ url: String) {
    #expect(code(url).safeURL != nil)
    #expect(code(url, link: false).safeURL == nil)
}

@Test(arguments: [
    "http://my-sso.awsapps.com/", "https://evil.example/", "https://my-sso.awsapps.com.evil.example/", "https://awsapps.com/",
    "https://a.b.awsapps.com/", "https://x@my-sso.awsapps.com/", "javascript:alert(1)", "https://device.sso.x.y.amazonaws.com/", "",
])
func everyOtherCodePageIsPlainText(_ url: String) {
    #expect(code(url).safeURL == nil)
}

@Test func codesSayWhenTheyExpire() {
    let c = code("x")
    #expect(c.expiry(at: Date(timeIntervalSince1970: 10)) == "expired")
    #expect(c.expiry(at: Date(timeIntervalSince1970: 0)) == "expires in 10s")
    #expect(c.expiry(at: Date(timeIntervalSince1970: -80)) == "expires in 2m")
}

@Test func anExpiredBypassReadsAsNormal() {
    let at = Date(timeIntervalSince1970: 100)
    #expect(ModeLabel("bypass", expiresAt: 100_000, at: at).text == "NORMAL")
    #expect(ModeLabel("bypass", expiresAt: 165_000, at: at).text == "BYPASS 1:05")
    #expect(ModeLabel("bypass", expiresAt: 3_800_000, at: at).text == "BYPASS 1:01:40")
    #expect(ModeLabel("bypass", expiresAt: nil, at: at).text == "BYPASS")
    #expect(ModeLabel("lockdown", expiresAt: nil, at: at) .tone == .danger)
    #expect(ModeLabel("odd", expiresAt: nil, at: at).tone == .warning)
}

@Test func agesReadTheServersTimestamps() throws {
    let date = try #require(Age.date("2026-11-05T12:00:00.123Z"))
    #expect(Age.date("2026-11-05T12:00:00Z") != nil)
    #expect(Age.date("t") == nil)
    #expect(Age.text(date, at: date) == "now")
    #expect(Age.text(date, at: date.addingTimeInterval(120)) == "2m")
    #expect(Age.text(date, at: date.addingTimeInterval(7300)) == "2h")
    #expect(Age.text(date, at: date.addingTimeInterval(200_000)) == "2d")
    #expect(Age.text(nil, at: date) == "")
}

@Test func modeSendsOnlyTheFieldsTheServerKnows() async throws {
    let transport = FakeTransport(200, #"{"ok":true}"#)
    try await client(transport).setMode("bypass", duration: .hour, confirm: true, session: "tok")
    try await client(transport).setMode("lockdown", confirm: false, session: "tok")
    let bodies = try transport.sent.map { try #require(try JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Any]) }
    #expect(Set(bodies[0].keys) == ["mode", "duration", "confirm"])
    #expect(bodies[0]["duration"] as? String == "1h")
    #expect(Set(bodies[1].keys) == ["mode", "confirm"])
    #expect(transport.sent[0].value(forHTTPHeaderField: "Authorization") == "Bearer tok")
    #expect(transport.sent[0].value(forHTTPHeaderField: "Content-Type") == "application/json")
}

@Test(arguments: [(401, BrokerError.locked), (403, .notAllowed), (404, .missing), (409, .changed), (422, .refused("why")), (503, .brokerDown), (500, .server(500))])
func everySessionRefusalIsItsOwnErrorAndIsNotRetried(_ status: Int, _ want: BrokerError) async throws {
    let transport = FakeTransport(status, #"{"error":"why"}"#)
    await #expect(throws: want) { try await client(transport).dismissAlert("a1", session: "tok") }
    #expect(transport.sent.count == 1)
}

@Test func aboutToleratesMissingLists() throws {
    let about = try JSONDecoder().decode(About.self, from: Data(#"{"version":"v1","brokerConnected":true,"machines":null}"#.utf8))
    #expect(about.version == "v1")
    #expect(about.machines.isEmpty && about.approvalMachines.isEmpty)
}
