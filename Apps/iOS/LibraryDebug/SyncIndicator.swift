import Foundation
import Persistence

/// The Library's one sync indicator: whether it is up to date with iCloud, and how much space it takes on this device.
struct SyncIndicator: Equatable, Sendable {
    /// Nil until the store reports one.
    let status: SyncStatus?
    /// Nil until measured.
    let storageUsed: Int64?

    var label: String {
        switch status {
        case nil: String(localized: "Checking iCloud", comment: "Sync status: the Library hasn't heard from iCloud yet.")
        case .synced: String(localized: "Synced", comment: "Sync status: everything is in iCloud.")
        case .syncing: String(localized: "Syncing", comment: "Sync status: changes are waiting to reach iCloud.")
        case .offline: String(localized: "Offline", comment: "Sync status: iCloud is unavailable.")
        case .iCloudFull: String(localized: "iCloud full", comment: "Sync status: the user's iCloud storage is full.")
        case .error: String(localized: "Sync error", comment: "Sync status: sync failed; the explanation gives the reason.")
        }
    }

    /// An SF Symbol for the status.
    var symbol: String {
        switch status {
        case nil: "icloud"
        case .synced: "checkmark.icloud"
        case .syncing: "arrow.triangle.2.circlepath.icloud"
        case .offline: "icloud.slash"
        case .iCloudFull, .error: "exclamationmark.icloud"
        }
    }

    /// What the status means for the user's changes.
    var explanation: String {
        switch status {
        case nil:
            String(localized: "Checking whether your Library is up to date in iCloud.")
        case .synced:
            String(localized: "Your Library is up to date in iCloud.")
        case .syncing:
            String(localized: "Your changes are on their way to iCloud.")
        case .offline:
            String(localized: "iCloud is unavailable. Your changes are kept on this device and sync when iCloud is back.")
        case .iCloudFull:
            String(localized: "Your iCloud storage is full. Your changes are kept on this device and sync when there is space.")
        case .error(let message):
            String(localized: "Your Library couldn’t sync with iCloud: \(message)",
                   comment: "Sync status explanation; the message is the reason sync failed.")
        }
    }

    /// For example "24 kB on this device".
    var storage: String? {
        storageUsed.map {
            String(localized: "\($0.formatted(.byteCount(style: .file, spellsOutZero: false))) on this device",
                   comment: "How much space the Library takes on this device, e.g. 24 kB on this device.")
        }
    }

    /// The status and the storage on one line, for example "Offline · 24 kB on this device".
    var summary: String {
        guard let storage else { return label }
        return String(localized: "\(label) · \(storage)", comment: "Sync indicator: the sync status, then the storage used.")
    }
}
