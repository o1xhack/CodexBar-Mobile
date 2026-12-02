import Foundation

/// Warm feed-only discovery: a write to an existing file does not change its parent directory's
/// mtime. Cycle through entries (not file contents) across refreshes, including archived partitions.
struct ProductivityCodexInventory {
    private var walks: [URL: FileManager.DirectoryEnumerator] = [:]
    private var lastRoot = ""

    mutating func visit(
        roots: [URL],
        since: Date?,
        limit: Int = CostUsageScanner.codexCatchUpScanCandidateLimit,
        check: CostUsageScanner.CancellationCheck,
        found: (URL, URL) -> Void) throws
    {
        let active = Set(roots)
        self.walks = self.walks.filter { active.contains($0.key) }
        let ordered = active.sorted { $0.path < $1.path }
        let split = ordered.firstIndex { $0.path > self.lastRoot } ?? ordered.endIndex
        var remaining = limit
        for root in ordered[split...] + ordered[..<split] {
            guard remaining > 0 else { return }
            self.lastRoot = root.path
            if self.walks[root] == nil {
                self.walks[root] = FileManager.default.enumerator(
                    at: root.resolvingSymlinksInPath(),
                    includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
            }
            while remaining > 0 {
                try check()
                remaining -= 1
                guard let url = self.walks[root]?.nextObject() as? URL else {
                    self.walks[root] = nil
                    break // Start a fresh inventory on a subsequent tick, never twice in this one.
                }
                guard url.pathExtension.lowercased() == "jsonl",
                      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                      values.isRegularFile == true, let modified = values.contentModificationDate,
                      since.map({ modified >= $0 }) ?? true else { continue }
                found(root, url)
            }
        }
    }
}
