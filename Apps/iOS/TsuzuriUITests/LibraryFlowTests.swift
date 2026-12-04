import XCTest

/// End-to-end flows through the Library screen, driving the real app in the iOS Simulator.
///
/// XCTest, not Swift Testing: XCUITest only runs from `XCTestCase`. Every test launches the app with
/// `-TsuzuriUITesting`, so it opens its own empty Library (named by `TSUZURI_UI_TEST_LIBRARY`) with iCloud
/// unavailable, and never touches the simulator's real Library or iCloud. A seeded launch (`TSUZURI_UI_TEST_SEED=1`)
/// starts instead with three books and the sample comic: by name Kokoro, Night on the Galactic Railroad, Rashōmon
/// and Sample Work; by recently added the reverse of Rashōmon, Sample Work, Kokoro, Night on the Galactic Railroad.
/// A launch naming fixture EPUBs (`TSUZURI_UI_TEST_IMPORT`) makes Import EPUBs import those, bundled from
/// `Fixtures/epub`, instead of showing the Files picker.
@MainActor
final class LibraryFlowTests: XCTestCase {
    /// A fresh simulator's first launch can take well over a minute on an Intel Mac.
    private static let launchTimeout: TimeInterval = 180
    private static let timeout: TimeInterval = 20
    private static let seedByName = ["Kokoro", "Night on the Galactic Railroad", "Rashōmon", "Sample Work"]
    private static let seedByRecentlyAdded = ["Night on the Galactic Railroad", "Kokoro", "Sample Work", "Rashōmon"]

    private var app: XCUIApplication!
    /// This test's Library directory name; a relaunch with the same name reopens the same Library.
    private var libraryName = ""

    override func setUp() async throws {
        continueAfterFailure = false
        libraryName = "UITest-\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        app?.terminate()
    }

    // MARK: - Empty Library, About and sync

    func testAnEmptyLibraryOffersImportFromFilesAndAboutShowsTheBuildAndAcknowledgements() {
        app = launchApp()
        XCTAssertTrue(emptyLibrary.waitForExistence(timeout: Self.timeout))
        XCTAssertTrue(app.staticTexts["Your Library Is Empty"].exists)
        XCTAssertFalse(workRow.exists)

        app.buttons["emptyLibraryImport"].tap()
        // The system's picker is slow to open on a busy machine, and shows two Cancel buttons while it settles.
        let cancelPicker = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancelPicker.waitForExistence(timeout: 60), "The Files picker never appeared")
        cancelPicker.tap()
        XCTAssertTrue(cancelPicker.waitForNonExistence(timeout: Self.timeout))
        XCTAssertTrue(emptyLibrary.exists)

        app.buttons["about"].tap()
        let build = app.staticTexts["buildInfo"]
        XCTAssertTrue(build.waitForExistence(timeout: Self.timeout))
        XCTAssertTrue(build.label.hasPrefix("Build "), build.label)
        app.buttons["acknowledgements"].tap()
        let notices = app.staticTexts["acknowledgementsText"]
        XCTAssertTrue(notices.waitForExistence(timeout: Self.timeout))
        XCTAssertTrue(notices.label.hasPrefix("Third-party software in Tsuzuri"), notices.label)
    }

    func testTheOneSyncIndicatorShowsOfflineWithStorageAndExplainsIt() {
        app = launchApp()
        let indicator = app.buttons["syncStatus"]
        XCTAssertTrue(eventually { indicator.exists && indicator.label.contains("on this device") }, indicator.label)
        XCTAssertTrue(indicator.label.contains("Offline"), indicator.label)

        indicator.tap()
        XCTAssertTrue(app.staticTexts["iCloud is unavailable. Your changes are kept on this device and sync when iCloud is back."]
            .waitForExistence(timeout: Self.timeout))
        app.buttons["Done"].tap()

        addSampleWork()
        XCTAssertEqual(workRows.count, 1)
        XCTAssertTrue(indicator.label.contains("Offline"), indicator.label)
    }

    // MARK: - Adding, opening, renaming, deleting

    func testAddingASampleWorkShowsItWithOnePage() {
        app = launchApp()
        addSampleWork()

        XCTAssertEqual(workRows.count, 1)
        XCTAssertTrue(workRow.label.contains("Sample Work"), workRow.label)
        XCTAssertTrue(workRow.label.contains("1 Page"), workRow.label)
        XCTAssertFalse(emptyLibrary.exists)
    }

    func testTappingAComicShowsItsPageUntilDone() {
        app = launchApp()
        addSampleWork()

        workRow.tap()
        let page = app.images["pageImage"]
        XCTAssertTrue(page.waitForExistence(timeout: Self.timeout))
        XCTAssertGreaterThan(page.frame.width, 0)

        app.buttons["Done"].tap()
        XCTAssertTrue(page.waitForNonExistence(timeout: Self.timeout))
        XCTAssertTrue(workRow.exists)
    }

    func testRenamingFromTheVisibleActionsRefusesABlankNameAndSavesTheTrimmedOne() {
        app = launchApp()
        addSampleWork()

        let alert = openRenameAlert(from: openActionsMenu())
        let field = alert.textFields.firstMatch
        let save = alert.buttons["Save"]
        clear(field)
        field.typeText("   ")
        XCTAssertFalse(save.isEnabled, "Save must be disabled for a blank name")

        field.typeText("  Night Market  ")
        XCTAssertTrue(save.isEnabled)
        save.tap()

        XCTAssertTrue(waitForRow(named: "Night Market"))
        XCTAssertFalse(workRow.label.contains("  Night Market"), workRow.label)
        XCTAssertFalse(workRow.label.contains("Sample Work"), workRow.label)
    }

    func testARenamedWorkSurvivesARelaunch() {
        app = launchApp()
        addSampleWork()
        let alert = openRenameAlert(from: openContextMenu())
        clear(alert.textFields.firstMatch)
        alert.textFields.firstMatch.typeText("Kept Across Launches")
        alert.buttons["Save"].tap()
        XCTAssertTrue(waitForRow(named: "Kept Across Launches"))

        app.terminate()
        app = launchApp()

        XCTAssertTrue(waitForRow(named: "Kept Across Launches"))
        XCTAssertEqual(workRows.count, 1)
    }

    func testDeletingAsksFirstSayingItLeavesEveryDeviceAndCancelKeepsTheWork() {
        app = launchApp()
        addSampleWork()

        openActionsMenu().buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["This removes the Work and its files from this device, your other devices and iCloud."]
            .waitForExistence(timeout: Self.timeout))
        answerDeleteConfirmation(for: "Sample Work", delete: false)
        XCTAssertTrue(workRow.waitForExistence(timeout: Self.timeout))
        XCTAssertEqual(workRows.count, 1)

        openContextMenu().buttons["Delete"].tap()
        answerDeleteConfirmation(for: "Sample Work", delete: true)
        XCTAssertTrue(workRow.waitForNonExistence(timeout: Self.timeout))
        XCTAssertTrue(emptyLibrary.waitForExistence(timeout: Self.timeout))
    }

    // MARK: - Importing EPUBs

    func testImportingAnEPUBShowsTheBookWithItsCover() {
        app = launchApp(imports: ["epub3-calibre.epub"])
        XCTAssertTrue(emptyLibrary.waitForExistence(timeout: Self.timeout))

        app.buttons["emptyLibraryImport"].tap()
        XCTAssertTrue(waitForFileImport("epub3-calibre.epub", saying: "Added to your Library as “The Sign of the Four”"))
        XCTAssertTrue(importSummary.label.contains("Import Finished"), importSummary.label)
        XCTAssertTrue(importSummary.label.contains("1 imported"), importSummary.label)
        closeImport()

        XCTAssertTrue(waitForRow(named: "The Sign of the Four"))
        XCTAssertTrue(workRow.label.contains("Arthur Conan Doyle"), workRow.label)
        XCTAssertTrue(eventually { self.showsTheCalibreCover(self.workRow) }, "The Library shows no cover for the book")
    }

    func testADRMProtectedEPUBIsRefusedWithTheExplanation() {
        app = launchApp(imports: ["drm-rights.epub"])
        XCTAssertTrue(emptyLibrary.waitForExistence(timeout: Self.timeout))

        app.buttons["emptyLibraryImport"].tap()
        XCTAssertTrue(waitForFileImport("drm-rights.epub", saying: "This EPUB is copy-protected (DRM), so Tsuzuri can’t open it."))
        XCTAssertTrue(fileImport("drm-rights.epub").label.contains("Import a DRM-free copy instead"))
        XCTAssertTrue(importSummary.label.contains("1 couldn’t be imported"), importSummary.label)
        closeImport()

        XCTAssertTrue(emptyLibrary.waitForExistence(timeout: Self.timeout))
        XCTAssertFalse(workRow.exists)
    }

    func testADamagedFileIsRefusedWithoutACrash() {
        app = launchApp(imports: ["bad-corrupt-package.epub"])
        XCTAssertTrue(emptyLibrary.waitForExistence(timeout: Self.timeout))

        app.buttons["emptyLibraryImport"].tap()
        XCTAssertTrue(waitForFileImport("bad-corrupt-package.epub", saying: "This file is damaged or isn’t an EPUB"))
        closeImport()

        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(emptyLibrary.waitForExistence(timeout: Self.timeout))
        XCTAssertFalse(workRow.exists)
    }

    func testImportingTwoEPUBsShowsEachOnesProgressAndAddsBoth() {
        app = launchApp(imports: ["epub3-calibre.epub", "epub2-reflowable.epub"])

        chooseImportFromTheAddMenu()
        XCTAssertTrue(waitForFileImport("epub3-calibre.epub", saying: "Added to your Library as “The Sign of the Four”"))
        XCTAssertTrue(waitForFileImport("epub2-reflowable.epub", saying: "Added to your Library as “A Study in Scarlet”"))
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "fileImport").count, 2)
        XCTAssertTrue(importSummary.label.contains("Import Finished"), importSummary.label)
        XCTAssertTrue(importSummary.label.contains("2 imported"), importSummary.label)
        closeImport()

        XCTAssertTrue(eventually { Set(self.workNames) == ["The Sign of the Four", "A Study in Scarlet"] }, "\(workNames)")
        XCTAssertTrue(workLabels.contains { $0.contains("A Study in Scarlet") && $0.contains("Arthur Conan Doyle") })
    }

    func testImportingTheSameEPUBTwiceGivesTwoWorks() {
        app = launchApp(imports: ["epub3-calibre.epub"])

        for _ in 0..<2 {
            chooseImportFromTheAddMenu()
            XCTAssertTrue(waitForFileImport("epub3-calibre.epub", saying: "Added to your Library"))
            closeImport()
        }

        XCTAssertTrue(eventually { self.workNames == ["The Sign of the Four", "The Sign of the Four"] }, "\(workNames)")
    }

    /// A large import keeps going behind the Library: hiding its status leaves a bar that brings it back. The import
    /// waits for the sheet to be hidden: one that finished first would rightly leave no bar, however slow the tap.
    func testAHiddenImportKeepsGoingAndItsStatusBarBringsItBack() {
        let count = 40
        app = launchApp(imports: Array(repeating: "epub3-calibre.epub", count: count),
                        arguments: ["-holdImportUntilHidden", "YES"])

        chooseImportFromTheAddMenu()
        let close = app.buttons["closeImport"]
        XCTAssertTrue(close.waitForExistence(timeout: Self.timeout))
        XCTAssertEqual(close.label, "Hide", "The import didn't wait to be hidden")
        close.tap()

        let bar = app.buttons["importStatus"]
        XCTAssertTrue(bar.waitForExistence(timeout: Self.timeout))
        XCTAssertTrue(workRow.waitForExistence(timeout: Self.timeout), "No Work appeared while importing")
        XCTAssertTrue(eventually(timeout: 120) { bar.label.contains("\(count) imported") }, bar.label)
        XCTAssertTrue(bar.label.contains("Import Finished"), bar.label)

        bar.tap()
        XCTAssertTrue(importSummary.waitForExistence(timeout: Self.timeout))
        XCTAssertTrue(importSummary.label.contains("\(count) imported"), importSummary.label)
        closeImport()
        XCTAssertTrue(bar.waitForNonExistence(timeout: Self.timeout))
    }

    func testTheImportStatusPassesTheAccessibilityAuditAtTheLargestTextSize() throws {
        app = launchApp(imports: ["epub3-calibre.epub", "drm-rights.epub"],
                        arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertTrue(emptyLibrary.waitForExistence(timeout: Self.timeout))

        app.buttons["emptyLibraryImport"].tap()
        XCTAssertTrue(eventually { self.importSummary.exists && self.importSummary.label.contains("Import Finished") })
        XCTAssertTrue(waitForFileImport("epub3-calibre.epub", saying: "Added to your Library"))
        // The first screen: the summary, with its refused count, and the first file's row, which every file's status
        // shares. Scrolled further, the audit judges the glass Done button against the text passing under it.
        try audit()
    }

    // MARK: - Seeded Library: books, sort, search, filter, layout

    func testBooksShowTheirAuthors() {
        app = launchApp(seeded: true)

        XCTAssertTrue(eventually { self.workLabels.count == 4 }, "\(workLabels)")
        XCTAssertTrue(workLabels.contains { $0.contains("Kokoro") && $0.contains("Natsume Sōseki") }, "\(workLabels)")
        XCTAssertTrue(workLabels.contains { $0.contains("Rashōmon") && $0.contains("Ryūnosuke Akutagawa") }, "\(workLabels)")
    }

    func testSortingByNameRecentlyAddedAndRecentlyOpened() {
        app = launchApp(seeded: true)
        XCTAssertTrue(eventually { self.workNames == Self.seedByName }, "\(workNames)")

        chooseViewOption("Recently Added")
        XCTAssertTrue(eventually { self.workNames == Self.seedByRecentlyAdded }, "\(workNames)")

        workRows.matching(NSPredicate(format: "label BEGINSWITH %@", "Sample Work")).firstMatch.tap()
        XCTAssertTrue(app.images["pageImage"].waitForExistence(timeout: Self.timeout))
        app.buttons["Done"].tap()
        chooseViewOption("Recently Opened")
        XCTAssertTrue(eventually { self.workNames.first == "Sample Work" }, "\(workNames)")

        chooseViewOption("Name")
        XCTAssertTrue(eventually { self.workNames == Self.seedByName }, "\(workNames)")
    }

    func testSearchFindsWorksByNameOrAuthor() {
        app = launchApp(seeded: true)
        XCTAssertTrue(eventually { self.workLabels.count == 4 })

        search(for: "soseki")
        XCTAssertTrue(eventually { self.workNames == ["Kokoro"] }, "\(workNames)")

        search(for: "railroad")
        XCTAssertTrue(eventually { self.workNames == ["Night on the Galactic Railroad"] }, "\(workNames)")

        search(for: "nothing like this")
        XCTAssertTrue(app.descendants(matching: .any)["noResults"].waitForExistence(timeout: Self.timeout))
        XCTAssertEqual(workRows.count, 0)
    }

    func testTheKindFilterShowsOnlyBooksOrOnlyComics() {
        app = launchApp(seeded: true)
        XCTAssertTrue(eventually { self.workLabels.count == 4 })

        chooseViewOption("Books")
        XCTAssertTrue(eventually { self.workNames == ["Kokoro", "Night on the Galactic Railroad", "Rashōmon"] }, "\(workNames)")

        chooseViewOption("Comics")
        XCTAssertTrue(eventually { self.workNames == ["Sample Work"] }, "\(workNames)")

        chooseViewOption("All Works")
        XCTAssertTrue(eventually { self.workNames == Self.seedByName }, "\(workNames)")
    }

    func testTheListShowsTheSameWorksAndStaysAcrossARelaunch() {
        app = launchApp(seeded: true)
        XCTAssertTrue(eventually { self.workNames == Self.seedByName })

        chooseViewOption("List")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "workRow").firstMatch
            .waitForExistence(timeout: Self.timeout))
        XCTAssertTrue(app.tables.firstMatch.exists || app.collectionViews.firstMatch.exists, "The list is not showing")
        XCTAssertTrue(eventually { self.workNames == Self.seedByName }, "\(workNames)")

        app.terminate()
        app = launchApp(seeded: true)
        XCTAssertTrue(eventually { self.workNames == Self.seedByName }, "\(workNames)")
        XCTAssertTrue(app.tables.firstMatch.exists || app.collectionViews.firstMatch.exists, "The list did not stay")

        chooseViewOption("Grid")
        XCTAssertTrue(eventually { self.workNames == Self.seedByName }, "\(workNames)")
    }

    // MARK: - Accessibility

    func testTheLibraryPassesTheAccessibilityAudit() throws {
        app = launchApp(seeded: true)
        try auditGridAndList()
    }

    func testTheLibraryPassesTheAccessibilityAuditAtTheLargestTextSize() throws {
        app = launchApp(seeded: true, arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        try auditGridAndList()
    }

    func testTheEmptyLibraryPassesTheAccessibilityAuditAtTheLargestTextSize() throws {
        app = launchApp(arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertTrue(emptyLibrary.waitForExistence(timeout: Self.timeout))
        try audit()
    }

    // MARK: - Helpers

    private var workRows: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "workRow") }
    private var workRow: XCUIElement { workRows.firstMatch }
    private var emptyLibrary: XCUIElement { app.descendants(matching: .any)["emptyLibrary"] }
    /// Every shown Work's accessibility label, in screen order.
    private var workLabels: [String] { workRows.allElementsBoundByIndex.map(\.label) }
    /// Every shown Work's name: a Work's label starts with its name, then a comma and its details.
    private var workNames: [String] {
        workLabels.map { label in
            Self.seedByName.first { label.hasPrefix($0) } ?? String(label.prefix { $0 != "," })
        }
    }

    /// Launches the app on this test's Library and waits for the Library screen. `imports` are the bundled fixture
    /// EPUBs that Import EPUBs imports.
    private func launchApp(seeded: Bool = false, imports: [String] = [], arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-TsuzuriUITesting"] + arguments
        app.launchEnvironment = ["TSUZURI_UI_TEST_LIBRARY": libraryName, "TSUZURI_UI_TEST_SEED": seeded ? "1" : "0",
                                 "TSUZURI_UI_TEST_IMPORT": imports.joined(separator: ",")]
        app.launch()
        XCTAssertTrue(app.buttons["addWork"].waitForExistence(timeout: Self.launchTimeout),
                      "The Library screen never appeared")
        return app
    }

    private func addSampleWork() {
        let before = workRows.count
        app.buttons["addWork"].tap()
        let sample = app.buttons["addSampleWork"]
        XCTAssertTrue(sample.waitForExistence(timeout: Self.timeout), "No Add Sample Work in the add menu")
        sample.tap()
        XCTAssertTrue(eventually { self.workRows.count == before + 1 }, "No Work was added")
    }

    private var importSummary: XCUIElement { app.descendants(matching: .any)["importSummary"] }

    /// The import status row of the file named `name`.
    private func fileImport(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "fileImport")
            .matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }

    /// Whether the import status row of the file named `name` comes to say `status`.
    private func waitForFileImport(_ name: String, saying status: String) -> Bool {
        let row = fileImport(name)
        if eventually({ row.exists && row.label.contains(status) }) { return true }
        XCTFail("\(name): \(row.exists ? row.label : "no status row")")
        return false
    }

    private func chooseImportFromTheAddMenu() {
        app.buttons["addWork"].tap()
        let item = app.buttons["importEPUBs"]
        XCTAssertTrue(item.waitForExistence(timeout: Self.timeout), "No Import EPUBs in the add menu")
        item.tap()
    }

    /// Closes the finished import's status with its Done button.
    private func closeImport() {
        let close = app.buttons["closeImport"]
        XCTAssertTrue(close.waitForExistence(timeout: Self.timeout))
        XCTAssertEqual(close.label, "Done")
        close.tap()
        XCTAssertTrue(importSummary.waitForNonExistence(timeout: Self.timeout))
    }

    /// Whether the Work's picture shows the green of `epub3-calibre.epub`'s cover rather than the grey placeholder,
    /// sampled near the top of the card, where the grid draws the picture.
    private func showsTheCalibreCover(_ work: XCUIElement) -> Bool {
        guard work.exists, let image = work.screenshot().image.cgImage else { return false }
        let (width, height) = (image.width, image.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let offset = ((height / 10) * width + width / 2) * 4
        let (red, green, blue) = (Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2]))
        return green > red + 50 && green > blue + 25
    }

    /// Opens the View Options menu and picks the option named `name`.
    private func chooseViewOption(_ name: String) {
        app.buttons["viewOptions"].tap()
        let option = app.buttons[name]
        XCTAssertTrue(option.waitForExistence(timeout: Self.timeout), "No \(name) in View Options")
        option.tap()
        XCTAssertTrue(option.waitForNonExistence(timeout: Self.timeout))
    }

    private func search(for text: String) {
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: Self.timeout))
        field.tap()
        let current = field.value as? String ?? ""
        if current != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        field.typeText(text)
    }

    private func waitForRow(named name: String) -> Bool {
        eventually { self.workRow.exists && self.workRow.label.contains(name) }
    }

    /// Whether `condition` holds within `timeout`, checking it a few times a second.
    private func eventually(timeout: TimeInterval = LibraryFlowTests.timeout, _ condition: () -> Bool) -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            if condition() { return true }
            RunLoop.current.run(until: .now.addingTimeInterval(0.25))
        }
        return condition()
    }

    /// Taps the first Work's actions button and returns the app, once its menu is showing.
    private func openActionsMenu() -> XCUIApplication {
        app.buttons["workActions"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Rename"].waitForExistence(timeout: Self.timeout), "No actions menu")
        return app
    }

    /// Long-presses the first Work and returns the app, once the context menu is showing.
    private func openContextMenu() -> XCUIApplication {
        workRow.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Rename"].waitForExistence(timeout: Self.timeout), "No context menu")
        return app
    }

    private func openRenameAlert(from menu: XCUIApplication) -> XCUIElement {
        menu.buttons["Rename"].tap()
        let alert = app.alerts["Rename Work"]
        XCTAssertTrue(alert.waitForExistence(timeout: Self.timeout))
        return alert
    }

    /// Answers the delete confirmation with its `Delete` button, or cancels it: with its `Cancel` button where the
    /// OS shows one, else by tapping outside it (iOS 26 shows it on iPhone as a popover without a Cancel button).
    private func answerDeleteConfirmation(for name: String, delete: Bool) {
        let prompt = app.staticTexts["Delete “\(name)”?"]
        XCTAssertTrue(prompt.waitForExistence(timeout: Self.timeout), "No delete confirmation")
        if delete {
            app.buttons.matching(identifier: "Delete").element(boundBy: 0).tap()
        } else if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else {
            // The dialog is a popover anchored near the top; its dismiss region covers the screen behind it.
            app.otherElements["PopoverDismissRegion"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        }
        XCTAssertTrue(prompt.waitForNonExistence(timeout: Self.timeout))
    }

    private func clear(_ field: XCUIElement) {
        field.tap()
        let text = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count + 2))
    }

    /// Audits the seeded Library as a grid, then as a list. At the largest text sizes only the first Work or two fit on
    /// the screen, so it waits for one.
    private func auditGridAndList() throws {
        XCTAssertTrue(workRow.waitForExistence(timeout: Self.timeout))
        try audit()
        chooseViewOption("List")
        XCTAssertTrue(workRow.waitForExistence(timeout: Self.timeout))
        try audit()
    }

    /// Every audit issue fails the test except two from UIKit's own controls. At the largest text sizes the audit reports
    /// the search field's prompt as clipped although the field grows to show it whole. And it reports a navigation
    /// bar's text button (a sheet's Done) as not scaling with Dynamic Type, which bar buttons never do: they show the
    /// Large Content Viewer on a long press instead.
    private func audit() throws {
        try app.performAccessibilityAudit { [app] issue in
            guard let element = issue.element, let app else { return false }
            switch issue.auditType {
            case .textClipped: return element.elementType == .searchField
            case .dynamicType:
                return element.elementType == .button
                    && app.navigationBars.buttons.matching(NSPredicate(format: "label == %@", element.label)).firstMatch.exists
            default: return false
            }
        }
    }
}
