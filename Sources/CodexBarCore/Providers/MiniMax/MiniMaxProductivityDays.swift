#if os(macOS)
import Foundation

struct MiniMaxProductivityDays {
    /// Only bind the billing response to the group on its actual request, never to a profile
    /// label, a credential hash, or a group discovered independently in browser storage.
    static func group(cookie: String, bearer: String?, selectedGroup: String?) -> String? {
        let groups = cookie.split(separator: ";").compactMap { part -> String? in
            let pair = part.trimmingCharacters(in: .whitespaces)
                .split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, pair[0] == "minimax_group_id_v2" else { return nil }
            return String(pair[1])
        }
        guard groups.count == 1, let group = groups.first, (4...32).contains(group.utf8.count),
              group.first != "0", group.utf8.allSatisfy({ (48...57).contains($0) }),
              selectedGroup == nil || selectedGroup == group,
              let bearer, let claims = MiniMaxLocalStorageImporter.decodeJWTClaims(bearer) else { return nil }
        let ids = ["group_id", "groupId", "groupID"].compactMap { claims[$0] }
        guard !ids.isEmpty, ids.allSatisfy({ String(describing: $0) == group }) else { return nil }
        return group
    }

    private var days: [String: Int] = [:]
    private var zones: [String: TimeZone] = [:]
    private var excluded: Set<String> = []
    private var total: Int?
    private var received = 0
    private var oldestDay: String?
    private var newestFirst = true
    private var valid = true

    /// Accumulate alongside the existing page loop, without another request or retained payload.
    mutating func append(data: Data, records: [MiniMaxBillingRecord]) {
        guard self.valid else { return }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let page = try? decoder.decode(Page.self, from: data), page.totalCnt >= 0,
              page.chargeRecords.count == records.count,
              self.total == nil || self.total == page.totalCnt,
              page.chargeRecords.count <= page.totalCnt - self.received else { self.valid = false; return }
        self.total = page.totalCnt
        self.received += page.chargeRecords.count
        let previousBoundary = self.oldestDay
        for (row, counters) in zip(records, page.chargeRecords) {
            guard let day = row.ymd, Self.isCalendarDay(day), day <= (previousBoundary ?? day) else {
                self.valid = false
                return
            }
            // Without record IDs a split day cannot distinguish repeated page-boundary rows.
            if day == previousBoundary { self.excluded.insert(day) }
            if let oldestDay = self.oldestDay, day > oldestDay { self.newestFirst = false }
            self.oldestDay = min(self.oldestDay ?? day, day)
            if let result = row.recordResult, result.caseInsensitiveCompare("SUCCESS") != .orderedSame { continue }
            if let time = row.consumeTime,
               let offset = time.range(of: #"(?:Z|[+-][0-9]{2}:[0-9]{2})$"#, options: .regularExpression)
            {
                guard let instant = try? Date.ISO8601FormatStyle(includingFractionalSeconds: time.contains("."))
                    .parse(time),
                    let zone = Self.timeZone(for: String(time[offset])),
                    self.zones[day] == nil || self.zones[day] == zone,
                    Self.day(instant, zone: zone) == day else { self.excluded.insert(day); continue }
                self.zones[day] = zone
            }
            guard let count = counters.tokens, let sum = CheckedSum.integers([self.days[day] ?? 0, count]) else {
                self.excluded.insert(day)
                continue
            }
            self.days[day] = sum
        }
    }

    func facts(region: MiniMaxAPIRegion, group: String, now: Date, stoppedAtWindow: Bool) -> [ProductivityFact] {
        guard self.valid, let total, total == self.received || (stoppedAtWindow && self.newestFirst) else { return [] }
        return self.days.keys.sorted().compactMap { day in
            let zone = self.zones[day]
            // If the source omitted its zone, accept only dates closed in every civil zone;
            // never manufacture UTC midnight or infer a zone from the Mac/region.
            let today = Self.day(now, zone: zone ?? TimeZone(secondsFromGMT: -12 * 3600)!)
            let lower = Self.day(
                now.addingTimeInterval(-29 * 86400),
                zone: zone ?? TimeZone(secondsFromGMT: 14 * 3600)!)
            guard day < today, day >= lower, !self.excluded.contains(day),
                  total == self.received || day != self.oldestDay, let count = self.days[day],
                  let id = try? CanonicalSyncJSON.hash(["minimax-billing-day-v1", region.rawValue, group, day])
            else { return nil }
            return .day(
                source: "minimax",
                id: id,
                day: day,
                timeZone: zone?.identifier ?? "source-local",
                tokens: count)
        }
    }

    private static func day(_ instant: Date, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return CostUsageLocalDay.key(from: instant, calendar: calendar)
    }

    private static func isCalendarDay(_ day: String) -> Bool {
        guard day.utf8.count == 10,
              let date = try? Date.ISO8601FormatStyle().year().month().day().parse(day) else { return false }
        return Self.day(date, zone: .gmt) == day
    }

    private static func timeZone(for suffix: String) -> TimeZone? {
        if suffix == "Z" { return TimeZone(secondsFromGMT: 0) }
        guard suffix != "-00:00", let hour = Int(suffix.dropFirst().prefix(2)), let minute = Int(suffix.suffix(2)),
              hour <= 14, minute < 60 else { return nil }
        return TimeZone(secondsFromGMT: (suffix.first == "-" ? -1 : 1) * (hour * 3600 + minute * 60))
    }

    private struct Page: Decodable {
        let totalCnt: Int
        let chargeRecords: [Row]
    }

    private struct Row: Decodable {
        let consumeToken: Count?
        let consumeInputToken: Count?
        let consumeOutputToken: Count?

        var tokens: Int? {
            if let total = self.consumeToken?.value, total > 0 { return total }
            if let input = self.consumeInputToken?.value, let output = self.consumeOutputToken?.value {
                return CheckedSum.integers([input, output])
            }
            return self.consumeInputToken == nil && self.consumeOutputToken == nil ? self.consumeToken?.value : nil
        }
    }

    private struct Count: Decodable {
        let value: Int

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let integer = try? container.decode(Int.self)
            guard let count = integer ?? (try? container.decode(String.self)).flatMap(Int.init), count >= 0 else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid count")
            }
            self.value = count
        }
    }
}
#endif
