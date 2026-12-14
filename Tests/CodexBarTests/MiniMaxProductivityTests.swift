#if os(macOS)
import Foundation
import Testing
@testable import CodexBarCore

struct MiniMaxProductivityTests {
    private let row: [String: String] = [
        "consume_token": "12", "ymd": "2026-05-16", "consume_time": "2026-05-16T00:10:00+08:00",
    ]

    private func facts(
        _ rows: [[String: String]],
        total: Int? = nil,
        group: String = "12345") throws -> [ProductivityFact]
    {
        let now = try Date.ISO8601FormatStyle().parse("2026-05-17T12:00:00Z")
        let json = try JSONSerialization.data(withJSONObject: [
            "total_cnt": total ?? rows.count,
            "charge_records": rows,
        ])
        var collection = MiniMaxProductivityDays()
        try collection.append(data: json, records: MiniMaxBillingHistoryParser.decodePayload(data: json).chargeRecords)
        return collection.facts(region: .chinaMainland, group: group, now: now, stoppedAtWindow: false)
    }

    @Test
    func `closed billing day uses the source offset and replays across devices without another total`() throws {
        var split = self.row
        split["consume_token"] = nil
        split["consume_time"] = nil
        split["consume_input_token"] = "100"
        split["consume_output_token"] = "3"
        let days = try self.facts([self.row, split])
        #expect(days.count == 1)
        let day = try #require(days.first)
        #expect(day.isValid && day.source == "minimax" && day.at == nil)
        #expect(day.calendarDay == "2026-05-16" && day.tokens == 115)
        #expect(day.timeZone == TimeZone(secondsFromGMT: 8 * 3600)?.identifier)
        #expect(try self.facts([split, self.row]) == [day])
        #expect(try self.facts([self.row]).first?.id == day.id)
        #expect(try self.facts([self.row], group: "54321").first?.id != day.id)
    }

    @Test
    func `incomplete pagination unknown counts and open days are not totals`() throws {
        #expect(try self.facts([self.row], total: 2).isEmpty)
        for (key, value): (String, String?) in [
            ("consume_token", nil), ("consume_token", "1.5"), ("consume_token", "-2"),
            ("ymd", "2026-02-30"),
        ] {
            var broken = self.row
            broken[key] = value
            #expect(try self.facts([self.row, broken]).isEmpty)
        }
        var open = self.row
        open["ymd"] = "2026-05-17"
        open["consume_time"] = "2026-05-17T00:10:00+08:00"
        #expect(try self.facts([open]).isEmpty)
    }

    @Test
    func `page boundaries retain only complete source local days and never create midnight events`() throws {
        var collection = MiniMaxProductivityDays()
        let now = try Date.ISO8601FormatStyle().parse("2026-05-17T12:00:00Z")
        for labels in [["16", "15"], ["15", "14"]] {
            let rows = labels.map { ["ymd": "2026-05-\($0)", "consume_token": "9"] }
            let data = try JSONSerialization.data(withJSONObject: ["total_cnt": 4, "charge_records": rows])
            try collection.append(
                data: data,
                records: MiniMaxBillingHistoryParser.decodePayload(data: data).chargeRecords)
        }
        let facts = collection.facts(region: .global, group: "12345", now: now, stoppedAtWindow: false)
        #expect(facts.compactMap(\.calendarDay) == ["2026-05-14", "2026-05-16"])
        #expect(facts.allSatisfy { $0.isValid && $0.tokens == 9 && $0.timeZone == "source-local" && $0.at == nil })
        var dateOnly = self.row
        dateOnly["consume_time"] = nil
        #expect(try self.facts([dateOnly]).first?.id == self.facts([self.row]).first?.id)
    }

    @Test
    func `billing group follows corroborated request credentials not a label or rotating token`() {
        let claims = Data(#"{"group_id":"12345"}"#.utf8).base64EncodedString()
        let cookie = "session=synthetic; minimax_group_id_v2=12345"
        for signature in ["a", "b"] {
            let bearer = "test.\(claims).\(signature)"
            #expect(MiniMaxProductivityDays.group(cookie: cookie, bearer: bearer, selectedGroup: nil) == "12345")
            #expect(MiniMaxProductivityDays.group(cookie: cookie, bearer: bearer, selectedGroup: "54321") == nil)
            #expect(MiniMaxProductivityDays
                .group(cookie: "session=synthetic", bearer: bearer, selectedGroup: nil) == nil)
        }
        #expect(MiniMaxProductivityDays.group(cookie: cookie, bearer: "opaque", selectedGroup: nil) == nil)
        #expect(MiniMaxProductivityDays.group(cookie: cookie, bearer: nil, selectedGroup: nil) == nil)
    }
}
#endif
