import CloudKit
import Foundation

/// V1 projection for a reader's local transaction. Unknown record types belong to other protocols.
struct ProductivityMeasurement {
    enum Value: Equatable {
        case event(at: Date, tokens: Int64)
        case day(date: String, timeZone: String, tokens: Int64)
        case revoked
    }

    enum DecodingError: Error { case invalidRecord }

    let recordName: String
    let source: String
    let value: Value

    init?(_ record: CKRecord) throws {
        guard record.recordType == "ProductivityUsageV1" else { return nil }
        self.recordName = record.recordID.recordName
        guard let source = record["source"] as? String,
              ["codex", "claude", "pi", "cursor", "minimax"].contains(source),
              self.recordName.hasPrefix(source + "-"),
              self.recordName.dropFirst(source.count + 1).range(of: #"\A[0-9a-f]{64}\z"#, options: .regularExpression) != nil
        else { throw DecodingError.invalidRecord }
        self.source = source
        switch record["kind"] as? String {
        case "revoked":
            guard ["tokens", "occurredAt", "timeZone", "calendarDay"].allSatisfy({ record[$0] == nil })
            else { throw DecodingError.invalidRecord }
            self.value = .revoked
        case "event":
            guard let at = record["occurredAt"] as? Date, at.timeIntervalSince1970.isFinite,
                  record["calendarDay"] == nil, record["timeZone"] == nil else { throw DecodingError.invalidRecord }
            self.value = try .event(at: at, tokens: Self.count(record))
        case "day":
            guard let date = record["calendarDay"] as? String, let zone = record["timeZone"] as? String,
                  record["occurredAt"] == nil, date.utf8.count == 10,
                  date.range(of: #"^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$"#, options: .regularExpression) != nil,
                  zone == "source-local" || TimeZone(identifier: zone) != nil else { throw DecodingError.invalidRecord }
            self.value = try .day(date: date, timeZone: zone, tokens: Self.count(record))
        default: throw DecodingError.invalidRecord
        }
    }

    private static func count(_ record: CKRecord) throws -> Int64 {
        guard let count = record["tokens"] as? NSNumber, CFGetTypeID(count) != CFBooleanGetTypeID(),
              let value = Int64(count.stringValue), value >= 0 else { throw DecodingError.invalidRecord }
        return value
    }
}
