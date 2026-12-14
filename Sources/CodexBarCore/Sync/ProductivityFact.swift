import Foundation

public struct ProductivityFact: Codable, Equatable, Sendable {
    enum Kind: String, Codable { case event, day, revoked }

    let source: String
    let id: String
    let kind: Kind
    let at: Date?
    let calendarDay: String?
    let timeZone: String?
    let tokens: Int?

    public static func event(source: String, id: String, at: Date, tokens: Int) -> Self {
        // CloudKit timestamps round-trip at millisecond precision.
        let instant = Date(timeIntervalSince1970: (at.timeIntervalSince1970 * 1000).rounded() / 1000)
        return Self(source: source, id: id, kind: .event, at: instant, calendarDay: nil, timeZone: nil, tokens: tokens)
    }

    public static func day(source: String, id: String, day: String, timeZone: String, tokens: Int) -> Self {
        Self(source: source, id: id, kind: .day, at: nil, calendarDay: day, timeZone: timeZone, tokens: tokens)
    }

    public static func revoke(source: String, id: String) -> Self {
        Self(source: source, id: id, kind: .revoked, at: nil, calendarDay: nil, timeZone: nil, tokens: nil)
    }

    var recordName: String {
        "\(self.source)-\(self.id)"
    }

    var isValid: Bool {
        // Provider-specific by design: these wire IDs have measured fact producers; provider registration alone
        // does not establish a productivity record namespace.
        guard ["codex", "claude", "pi", "cursor", "minimax"].contains(self.source),
              self.id.utf8.count == 64,
              self.id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return false }
        switch self.kind {
        case .revoked: return self == .revoke(source: self.source, id: self.id)
        case .event:
            guard let at, at.timeIntervalSince1970.isFinite, let tokens, tokens >= 0 else { return false }
            return self.calendarDay == nil && self.timeZone == nil
        case .day:
            guard self.at == nil, let day = self.calendarDay, let zone = self.timeZone,
                  let tokens, tokens >= 0, day.utf8.count == 10,
                  zone == "source-local" || TimeZone(identifier: zone) != nil else { return false }
            return day.range(
                of: #"^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$"#,
                options: .regularExpression) != nil
        }
    }

    /// A commutative, associative, idempotent merge; never use wall-clock write order for corrections.
    /// The source API supplies no causal revision, including for day totals. Conflicts in either
    /// direction are withdrawn: a maximum would silently overstate a corrected-down day.
    func joined(with other: Self) -> Self {
        precondition(self.recordName == other.recordName)
        if self == other { return self }
        if self.kind == .day, other.kind == .day, self.calendarDay == other.calendarDay, self.tokens == other.tokens {
            // A source date without a named zone is incomplete, not contradictory. Enrichment
            // works in either order; two different known zones still have no causal ordering.
            if self.timeZone == "source-local" { return other }
            if other.timeZone == "source-local" { return self }
        }
        return .revoke(source: self.source, id: self.id)
    }
}
