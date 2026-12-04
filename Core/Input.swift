import Foundation

struct BrokerHost: Equatable, Sendable {
    let name: String
    var origin: String { "https://\(name)" }

    init?(_ typed: String) {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("https://") { s.removeFirst("https://".count) }
        if s.hasSuffix("/") { s.removeLast() }
        let labels = s.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 4, s.hasSuffix(".ts.net"), s.count <= 253, labels.allSatisfy(Self.isLabel) else { return nil }
        name = s
    }

    private static func isLabel(_ l: Substring) -> Bool {
        (1...63).contains(l.count) && !l.hasPrefix("-") && !l.hasSuffix("-")
            && l.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }
}

struct EnrollCode: Equatable, Sendable {
    static let length = 10
    private static let alphabet = Set("ABCDEFGHJKMNPQRSTVWXYZ23456789")
    let value: String

    init?(_ typed: String) {
        let s = typed.uppercased().filter { $0 != "-" && !$0.isWhitespace }
        guard s.count == Self.length, s.allSatisfy(Self.alphabet.contains) else { return nil }
        value = s
    }
}
