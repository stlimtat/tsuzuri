import Foundation
import Testing

@Suite struct LibraryLaunchTests {
    private let temporary = URL(filePath: "/tmp/sandbox", directoryHint: .isDirectory)

    @Test func withoutTheArgumentTheAppOpensTheLiveLibrary() {
        let launch = LibraryLaunch(arguments: ["Tsuzuri"], environment: [LibraryLaunch.libraryDirectoryKey: "/tmp/x"],
                                   temporaryDirectory: temporary)

        #expect(launch == .live)
    }

    @Test func uiTestingWithoutADirectoryGetsANewOneUnderTemporary() {
        let launch = LibraryLaunch(arguments: ["Tsuzuri", "-TsuzuriUITesting"], environment: [:],
                                   temporaryDirectory: temporary, newName: { "fresh" })

        #expect(launch == .uiTesting(root: temporary.appending(path: "fresh", directoryHint: .isDirectory), seeded: false, imports: []))
    }

    @Test func eachUITestingLaunchWithoutADirectoryGetsADifferentOne() {
        let first = LibraryLaunch(arguments: ["-TsuzuriUITesting"], environment: [:], temporaryDirectory: temporary)
        let second = LibraryLaunch(arguments: ["-TsuzuriUITesting"], environment: [:], temporaryDirectory: temporary)

        #expect(first != second)
    }

    @Test func uiTestingReopensTheDirectoryTheEnvironmentNames() {
        let launch = LibraryLaunch(arguments: ["-TsuzuriUITesting"],
                                   environment: [LibraryLaunch.libraryDirectoryKey: "run-1"],
                                   temporaryDirectory: temporary)

        #expect(launch == .uiTesting(root: temporary.appending(path: "run-1", directoryHint: .isDirectory), seeded: false, imports: []))
    }

    @Test func anEmptyDirectoryIsIgnored() {
        let launch = LibraryLaunch(arguments: ["-TsuzuriUITesting"], environment: [LibraryLaunch.libraryDirectoryKey: ""],
                                   temporaryDirectory: temporary, newName: { "fresh" })

        #expect(launch == .uiTesting(root: temporary.appending(path: "fresh", directoryHint: .isDirectory), seeded: false, imports: []))
    }

    @Test func uiTestingIsSeededOnlyWhenTheEnvironmentSaysOne() {
        func seeded(_ value: String?) -> Bool {
            var environment = [LibraryLaunch.libraryDirectoryKey: "run-1"]
            environment[LibraryLaunch.seedKey] = value
            let launch = LibraryLaunch(arguments: ["-TsuzuriUITesting"], environment: environment, temporaryDirectory: temporary)
            guard case .uiTesting(_, let seeded, _, _) = launch else { return false }
            return seeded
        }

        #expect(seeded("1"))
        #expect(!seeded(nil))
        #expect(!seeded("0"))
        #expect(!seeded(""))
    }

    @Test func uiTestingImportsTheFixtureEPUBsTheEnvironmentNamesInOrder() {
        let launch = LibraryLaunch(arguments: ["-TsuzuriUITesting"],
                                   environment: [LibraryLaunch.importKey: "epub3-calibre.epub, drm-rights.epub,,epub3-calibre.epub"],
                                   temporaryDirectory: temporary, newName: { "fresh" })

        #expect(launch == .uiTesting(root: temporary.appending(path: "fresh", directoryHint: .isDirectory), seeded: false,
                                     imports: ["epub3-calibre.epub", "drm-rights.epub", "epub3-calibre.epub"]))
    }

    @Test func theImportSwitchAloneDoesNotLeaveTheLiveLibrary() {
        let launch = LibraryLaunch(arguments: ["Tsuzuri"], environment: [LibraryLaunch.importKey: "epub3-calibre.epub"],
                                   temporaryDirectory: temporary)

        #expect(launch == .live)
    }

    @Test func theSeedSwitchAloneDoesNotLeaveTheLiveLibrary() {
        let launch = LibraryLaunch(arguments: ["Tsuzuri"], environment: [LibraryLaunch.seedKey: "1"], temporaryDirectory: temporary)

        #expect(launch == .live)
    }

    @Test func uiTestingNamesTheRecordedCatalogResponses() {
        let launch = LibraryLaunch(arguments: ["-TsuzuriUITesting"],
                                   environment: [LibraryLaunch.libraryDirectoryKey: "run-1",
                                                 LibraryLaunch.catalogKey: "openlibrary-isbn-hit.json, openlibrary-work.json,"],
                                   temporaryDirectory: temporary)

        #expect(launch == .uiTesting(root: temporary.appending(path: "run-1", directoryHint: .isDirectory), seeded: false,
                                     imports: [], catalog: ["openlibrary-isbn-hit.json", "openlibrary-work.json"]))
    }
}
