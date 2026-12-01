import ComicStructure
import Foundation

/// When this device last opened each Work. It lives in local app storage, not in the Work record: saving the record
/// bumps `updatedAt`, so merely opening a Work here could win last-writer-wins over unsynced edits on another device.
struct LastOpenedStore {
    static let key = "lastOpenedAt"
    let defaults: UserDefaults

    func dates() -> [Work.ID: Date] {
        let stored = defaults.dictionary(forKey: Self.key) ?? [:]
        return Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in
            guard let id = UUID(uuidString: key), let date = value as? Date else { return nil }
            return (id, date)
        })
    }

    func record(_ id: Work.ID, openedAt date: Date) { update { $0[id.uuidString] = date } }

    func forget(_ id: Work.ID) { update { $0[id.uuidString] = nil } }

    private func update(_ change: (inout [String: Any]) -> Void) {
        var stored = defaults.dictionary(forKey: Self.key) ?? [:]
        change(&stored)
        defaults.set(stored, forKey: Self.key)
    }
}
