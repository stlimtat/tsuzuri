import Persistence
import Testing

/// What the Library's one sync indicator says for each `SyncStatus`, with the storage the Library uses.
@Suite struct SyncIndicatorTests {
    @Test func theLabelNamesEachStatus() {
        #expect(SyncIndicator(status: nil, storageUsed: nil).label == "Checking iCloud")
        #expect(SyncIndicator(status: .synced, storageUsed: nil).label == "Synced")
        #expect(SyncIndicator(status: .syncing, storageUsed: nil).label == "Syncing")
        #expect(SyncIndicator(status: .offline, storageUsed: nil).label == "Offline")
        #expect(SyncIndicator(status: .iCloudFull, storageUsed: nil).label == "iCloud full")
        #expect(SyncIndicator(status: .error("schema not deployed"), storageUsed: nil).label == "Sync error")
    }

    @Test func offlineAndICloudFullSayTheChangesAreKeptOnThisDevice() {
        for status in [SyncStatus.offline, .iCloudFull] {
            #expect(SyncIndicator(status: status, storageUsed: nil).explanation.contains("kept on this device"))
        }
    }

    @Test func anErrorExplainsWithItsMessage() {
        #expect(SyncIndicator(status: .error("schema not deployed"), storageUsed: nil).explanation
                .hasSuffix(": schema not deployed"))
    }

    @Test func everyProblemLooksDifferentFromSynced() {
        let synced = SyncIndicator(status: .synced, storageUsed: nil).symbol
        for status in [SyncStatus.syncing, .offline, .iCloudFull, .error("x")] {
            #expect(SyncIndicator(status: status, storageUsed: nil).symbol != synced)
        }
    }

    @Test func theSummaryAddsTheStorageUsedOnThisDevice() {
        let indicator = SyncIndicator(status: .offline, storageUsed: 24_000)

        #expect(indicator.storage == "24 kB on this device")
        #expect(indicator.summary == "Offline · 24 kB on this device")
    }

    @Test func untilStorageIsMeasuredTheSummaryIsTheStatus() {
        let indicator = SyncIndicator(status: .synced, storageUsed: nil)

        #expect(indicator.storage == nil)
        #expect(indicator.summary == "Synced")
    }
}
