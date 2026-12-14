#!/usr/bin/env bash
# The production writer and standalone client must agree on the CloudKit wire format.
# This check allocates CKRecords in memory. It does not require an iCloud login or make network calls.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
sync="$here/../../Sources/CodexBarCore/Sync"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun --sdk iphoneos swiftc -swift-version 6 -warnings-as-errors -typecheck \
  -target arm64-apple-ios17.0 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" "$here"/*.swift
cat > "$tmp/main.swift" <<'SWIFT'
import CloudKit
import Foundation

let id = String(repeating: "a", count: 64)
let at = Date(timeIntervalSince1970: 1796071267)
let rows: [(ProductivityFact, ProductivityMeasurement.Value, Set<String>)] = [
    (.event(source: "claude", id: id, at: at, tokens: 27), .event(at: at, tokens: 27),
     ["source", "kind", "occurredAt", "tokens"]),
    (.day(source: "minimax", id: id, day: "2026-11-29", timeZone: "Asia/Shanghai", tokens: 190),
     .day(date: "2026-11-29", timeZone: "Asia/Shanghai", tokens: 190),
     ["source", "kind", "calendarDay", "timeZone", "tokens"]),
    (.revoke(source: "claude", id: id), .revoked, ["source", "kind"]),
]
var saved: [String: CKRecord] = [:]
for (fact, expected, keys) in rows {
    let record = saved[fact.recordName] ?? CKRecord(recordType: ProductivityCloudTransport.recordType,
        recordID: CKRecord.ID(recordName: fact.recordName, zoneID: ProductivityReader.zoneID))
    ProductivityCloudTransport.write(fact, to: record)
    let read = try ProductivityMeasurement(record)
    precondition(read?.recordName == fact.recordName && read?.source == fact.source && read?.value == expected)
    precondition(Set(record.allKeys()) == keys, "Unexpected or stale fields on the wire")
    saved[fact.recordName] = record
}
precondition(saved.count == 2, "A withdrawal updates the original record")
precondition(ProductivityReader.containerID == ProductivityCloudTransport.containerID)
for (index, staleKey) in [(0, "calendarDay"), (0, "timeZone"), (1, "occurredAt"), (2, "tokens")] {
    let fact = rows[index].0
    let record = CKRecord(recordType: ProductivityCloudTransport.recordType,
        recordID: CKRecord.ID(recordName: fact.recordName, zoneID: ProductivityReader.zoneID))
    ProductivityCloudTransport.write(fact, to: record)
    switch staleKey {
    case "occurredAt": record[staleKey] = at
    case "tokens": record[staleKey] = 1
    case "timeZone": record[staleKey] = "UTC"
    default: record[staleKey] = "2026-11-29"
    }
    do { _ = try ProductivityMeasurement(record); fatalError("Receiver accepted stale \(staleKey)") }
    catch ProductivityMeasurement.DecodingError.invalidRecord {}
    do { _ = try ProductivityCloudTransport.read(record, matching: fact); fatalError("Writer accepted stale \(staleKey)") }
    catch ProductivityError.invalid {}
}
print("PASS: iOS typecheck, event/day/withdrawal, field allowlist and malformed-record refusal on both ends")
SWIFT
xcrun swiftc -swift-version 6 "$here"/*.swift "$sync/ProductivityFact.swift" \
  "$sync/ProductivityCloudTransport.swift" "$sync/ProductivityOutbox.swift" "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
