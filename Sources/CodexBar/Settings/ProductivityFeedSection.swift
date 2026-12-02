import CodexBarCore
import SwiftUI

struct ProductivityFeedSection: View {
    @Binding var enabled: Bool
    let phase: ProductivityFeed.Status.Phase
    let pending: Int
    let quarantined: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(L("Share token usage with Memory Trail"), isOn: self.$enabled)
                .toggleStyle(.checkbox)
                .disabled(!self.enabled && self.phase == .unavailable)
            Text(L("mobile_productivity_feed_consent"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if self.enabled || self.phase == .unavailable {
                Label(self.statusText, systemImage: "icloud")
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if self.enabled {
                Text(L("mobile_productivity_feed_pending", self.pending))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if self.quarantined > 0 {
                Label(
                    L("mobile_productivity_feed_quarantined", self.quarantined),
                    systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var statusText: String {
        switch self.phase {
        case .off, .stopped: L("Not sharing usage")
        case .checkingAccount: L("Checking your iCloud account…")
        case .ready: L("Ready to share usage")
        case .retrying: L("Waiting to retry")
        case .accountChanged: L("iCloud account changed. Turn sharing off and on to use this account.")
        case .backpressure: L("Queue full. Waiting for uploads.")
        case .storageError: L("Cannot access the local upload queue")
        case .unavailable: L("This build cannot access the Memory Trail iCloud container.")
        }
    }
}
