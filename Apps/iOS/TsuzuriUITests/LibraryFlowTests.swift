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
        // Contrast goes on its own: on iOS 27.3 the audit of everything flags that button without saying which element
        // it means, so there is nothing to measure again.
        try audit(.contrast)
        try audit(.all.subtracting(.contrast))
    }

    // MARK: - Editing a book's metadata

    func testEditingABooksTitleAndAuthorsPersistsAcrossARelaunch() {
        app = launchApp(imports: ["epub3-calibre.epub"])
        openImportedBook("The Sign of the Four")
        XCTAssertFalse(saveMetadata.isEnabled, "There is nothing to save yet")

        replaceText(of: "titleField", with: "The Sign of Four")
        replaceText(of: "authorNameField", with: "A. C. Doyle")
        scroll(to: "addAuthor").tap()
        XCTAssertTrue(eventually { self.elements("authorNameField").count == 2 })
        type("John Watson", into: elements("authorNameField").element(boundBy: 1))
        type("Watson, John", into: elements("authorSortNameField").element(boundBy: 1))
        saveAndWait()
        leaveBook()

        XCTAssertTrue(waitForRow(named: "The Sign of Four"))
        XCTAssertTrue(workRow.label.contains("A. C. Doyle and John Watson"), workRow.label)

        app.terminate()
        app = launchApp()
        XCTAssertTrue(waitForRow(named: "The Sign of Four"))
        workRow.tap()
        XCTAssertTrue(eventually { self.value(of: "titleField") == "The Sign of Four" }, value(of: "titleField"))
        XCTAssertEqual(elements("authorNameField").allElementsBoundByIndex.map { $0.value as? String }, ["A. C. Doyle", "John Watson"])
        scroll(to: "addAuthor")
        XCTAssertEqual(elements("authorSortNameField").allElementsBoundByIndex.last?.value as? String, "Watson, John")
        XCTAssertFalse(app.buttons["undoEdit"].isEnabled, "Undo must not outlive the open book")
    }

    func testUndoAndRedoStepThroughABooksEdits() {
        app = launchApp(imports: ["epub3-calibre.epub"])
        openImportedBook("The Sign of the Four")
        let (undo, redo) = (app.buttons["undoEdit"], app.buttons["redoEdit"])
        XCTAssertFalse(undo.isEnabled || redo.isEnabled)

        replaceText(of: "titleField", with: "Edited")
        replaceText(of: "sortTitleField", with: "Edited, The")
        undo.tap()
        XCTAssertTrue(eventually { self.value(of: "sortTitleField") == "Sign of the Four, The" }, value(of: "sortTitleField"))
        XCTAssertEqual(value(of: "titleField"), "Edited")
        undo.tap()
        XCTAssertTrue(eventually { self.value(of: "titleField") == "The Sign of the Four" }, value(of: "titleField"))
        XCTAssertFalse(undo.isEnabled)
        XCTAssertFalse(saveMetadata.isEnabled)

        redo.tap()
        XCTAssertTrue(eventually { self.value(of: "titleField") == "Edited" }, value(of: "titleField"))
        XCTAssertEqual(value(of: "sortTitleField"), "Sign of the Four, The")
        XCTAssertTrue(redo.isEnabled && saveMetadata.isEnabled)

        // Undo reaches back past a save, and what it brings back can be saved in turn.
        saveAndWait()
        undo.tap()
        XCTAssertTrue(eventually { self.value(of: "titleField") == "The Sign of the Four" }, value(of: "titleField"))
        XCTAssertTrue(saveMetadata.isEnabled)
    }

    func testLeavingWithUnsavedEditsAsksBeforeDiscardingThem() {
        app = launchApp(imports: ["epub3-calibre.epub"])
        openImportedBook("The Sign of the Four")
        leaveBook()
        XCTAssertTrue(waitForRow(named: "The Sign of the Four"), "Leaving an unedited book must not ask")

        workRow.tap()
        replaceText(of: "titleField", with: "Not Kept")
        swipeBack()
        XCTAssertTrue(element("titleField").exists, "Swiping back must not drop unsaved edits")
        app.buttons["backToLibrary"].tap()
        let alert = app.alerts["Discard your unsaved changes?"]
        XCTAssertTrue(alert.waitForExistence(timeout: Self.timeout))
        alert.buttons["Keep Editing"].tap()
        XCTAssertTrue(eventually { self.value(of: "titleField") == "Not Kept" })

        app.buttons["backToLibrary"].tap()
        XCTAssertTrue(alert.waitForExistence(timeout: Self.timeout))
        alert.buttons["Discard Changes"].tap()
        XCTAssertTrue(waitForRow(named: "The Sign of the Four"))
        workRow.tap()
        XCTAssertTrue(eventually { self.value(of: "titleField") == "The Sign of the Four" }, value(of: "titleField"))
    }

    func testABookNeedsATitleAndAValidISBNToSave() {
        app = launchApp(imports: ["epub2-reflowable.epub"])
        openImportedBook("A Study in Scarlet")
        replaceText(of: "titleField", with: "")
        XCTAssertTrue(element("titleProblem").waitForExistence(timeout: Self.timeout))
        XCTAssertFalse(saveMetadata.isEnabled)
        app.buttons["undoEdit"].tap()
        XCTAssertTrue(element("titleProblem").waitForNonExistence(timeout: Self.timeout))

        scroll(to: "isbnField")
        XCTAssertEqual(value(of: "isbnField"), "9781861972712")
        XCTAssertEqual(element("isbnCheck").label, "Valid ISBN")
        replaceText(of: "isbnField", with: "9780306406158")
        XCTAssertTrue(eventually { self.element("isbnCheck").label.contains("This isn’t a valid ISBN.") })
        XCTAssertFalse(saveMetadata.isEnabled)
        replaceText(of: "isbnField", with: "0-306-40615-2")
        XCTAssertTrue(eventually { self.element("isbnCheck").label == "Valid ISBN" })
        saveAndWait()
    }

    func testAuthorsCanBeReorderedAndRemoved() {
        app = launchApp(imports: ["epub3-calibre.epub"])
        openImportedBook("The Sign of the Four")
        scroll(to: "addAuthor").tap()
        XCTAssertTrue(eventually { self.elements("authorNameField").count == 2 })
        type("John Watson", into: elements("authorNameField").element(boundBy: 1))
        func names() -> [String?] { elements("authorNameField").allElementsBoundByIndex.map { $0.value as? String } }

        elements("authorActions").element(boundBy: 1).tap()
        app.buttons["Move Up"].tap()
        // A tap while the menu is still closing can miss.
        XCTAssertTrue(app.buttons["Move Up"].waitForNonExistence(timeout: Self.timeout))
        XCTAssertTrue(eventually { names() == ["John Watson", "Arthur Conan Doyle"] }, "\(names())")
        elements("authorActions").element(boundBy: 1).tap()
        app.buttons["Remove"].tap()
        XCTAssertTrue(app.buttons["Remove"].waitForNonExistence(timeout: Self.timeout))
        XCTAssertTrue(eventually { names() == ["John Watson"] }, "\(names())")
        saveAndWait()
        leaveBook()
        XCTAssertTrue(eventually { self.workRow.label.contains("John Watson") && !self.workRow.label.contains("Doyle") }, workRow.label)
    }

    func testEveryOtherFieldCanBeEditedAndSaved() {
        app = launchApp(imports: ["epub2-reflowable.epub"])
        openImportedBook("A Study in Scarlet")

        scroll(to: "seriesField")
        replaceText(of: "seriesField", with: "Holmes")
        replaceText(of: "seriesNumberField", with: "2.5")
        scroll(to: "publisherField")
        replaceText(of: "publisherField", with: "Ward Lock")
        replaceText(of: "dateField", with: "1888")
        scroll(to: "languageField").tap()
        XCTAssertTrue(app.buttons["Abkhazian"].waitForExistence(timeout: Self.timeout), "No language list")
        let languages = app.searchFields.firstMatch
        languages.tap()
        languages.typeText("French")
        app.buttons["French"].firstMatch.tap()
        XCTAssertTrue(eventually { self.element("languageField").label.contains("French") }, element("languageField").label)
        scroll(to: "descriptionField")
        replaceText(of: "descriptionField", with: "Two detectives.")
        scroll(to: "subjectField")
        replaceText(of: "subjectField", with: "Detectives")
        scroll(to: "addContributor").tap()
        type("Anne Translator", into: elements("contributorNameField").element(boundBy: 1))
        let role = scroll(to: elements("rolePicker").element(boundBy: 1), named: "rolePicker")
        XCTAssertTrue(role.label.contains("Translator") || (role.value as? String ?? "").contains("Translator"), role.debugDescription)
        saveAndWait()
        leaveBook()

        XCTAssertTrue(waitForRow(named: "A Study in Scarlet"))
        workRow.tap()
        XCTAssertTrue(element("titleField").waitForExistence(timeout: Self.timeout))
        scroll(to: "seriesNumberField")
        XCTAssertEqual(value(of: "seriesField"), "Holmes")
        XCTAssertEqual(value(of: "seriesNumberField"), "2.5")
        scroll(to: "languageField")
        XCTAssertEqual(value(of: "publisherField"), "Ward Lock")
        XCTAssertEqual(value(of: "dateField"), "1888")
        XCTAssertTrue(element("languageField").label.contains("French"))
        scroll(to: "descriptionField")
        XCTAssertEqual(value(of: "descriptionField"), "Two detectives.")
        scroll(to: "subjectField")
        XCTAssertEqual(value(of: "subjectField"), "Detectives")
        scroll(to: "addContributor")
        XCTAssertEqual(elements("contributorNameField").allElementsBoundByIndex.last?.value as? String, "Anne Translator")
    }

    /// VoiceOver reads an empty field by its label alone, and the audit doesn't ask for one.
    func testEveryTextFieldIsLabelled() {
        app = launchApp(imports: ["epub2-reflowable.epub"])
        openImportedBook("A Study in Scarlet")
        for (identifier, label) in [
            ("titleField", "Title"), ("sortTitleField", "Sort Title"), ("authorNameField", "Name"),
            ("authorSortNameField", "Sort Name"), ("seriesField", "Series"), ("seriesNumberField", "Number"),
            ("isbnField", "ISBN"), ("publisherField", "Publisher"), ("dateField", "Date"),
            ("descriptionField", "Description"), ("subjectField", "Subject"), ("contributorNameField", "Name"),
            ("contributorSortNameField", "Sort Name"),
        ] {
            XCTAssertEqual(element(identifier).label, label, identifier)
        }
    }

    func testASeriesNumberThatIsNotOneBlocksSave() {
        app = launchApp(imports: ["epub3-calibre.epub"])
        openImportedBook("The Sign of the Four")
        replaceText(of: "seriesNumberField", with: "1.2.3")
        XCTAssertTrue(element("seriesNumberProblem").waitForExistence(timeout: Self.timeout))
        XCTAssertFalse(saveMetadata.isEnabled)
        app.buttons["undoEdit"].tap()
        XCTAssertTrue(eventually { self.value(of: "seriesNumberField") == "2.5" }, value(of: "seriesNumberField"))
        XCTAssertFalse(element("seriesNumberProblem").exists)
        replaceText(of: "seriesNumberField", with: "4")
        saveAndWait()
        XCTAssertEqual(value(of: "seriesNumberField"), "4")
    }

    func testABookKeepsALanguage() {
        app = launchApp(imports: ["epub3-calibre.epub"])
        openImportedBook("The Sign of the Four")
        while element("languageField").exists {
            scroll(to: "languageActions").tap()
            app.buttons["Remove"].tap()
            XCTAssertTrue(app.buttons["Remove"].waitForNonExistence(timeout: Self.timeout))
        }
        XCTAssertTrue(element("languageProblem").waitForExistence(timeout: Self.timeout))
        XCTAssertFalse(saveMetadata.isEnabled)
    }

    func testChoosingACoverFromPhotosReplacesIt() {
        app = launchApp(imports: ["epub3-calibre.epub"])
        openImportedBook("The Sign of the Four")
        leaveBook()
        XCTAssertTrue(eventually { self.showsTheCalibreCover(self.workRow) }, "The Library never showed the EPUB's own cover")

        workRow.tap()
        XCTAssertTrue(app.buttons["coverFromPhotos"].waitForExistence(timeout: Self.timeout))
        app.buttons["coverFromPhotos"].tap()
        let photo = app.scrollViews.images.matching(NSPredicate(format: "label BEGINSWITH 'Photo, '")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 60), "The Photos picker shows no photo")
        // The picker runs in another process, so XCUITest calls its photos not hittable. It shows them before it takes
        // taps, so one it missed is made again.
        var taken = false
        for _ in 0..<3 where !taken {
            photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            taken = photo.waitForNonExistence(timeout: Self.timeout)
        }
        XCTAssertTrue(taken, "The Photos picker took no photo")
        XCTAssertTrue(eventually(timeout: 60) { self.saveMetadata.isEnabled }, "The photo did not become the cover")
        saveAndWait()
        leaveBook()
        XCTAssertTrue(eventually { !self.showsTheCalibreCover(self.workRow) }, "The Library still shows the old cover")
    }

    /// The Library's Rename writes the EPUB's own title, which the editor reads.
    func testRenamingABookInTheLibraryChangesItsTitle() {
        app = launchApp(imports: ["epub3-calibre.epub"])
        openImportedBook("The Sign of the Four")
        leaveBook()
        let alert = openRenameAlert(from: openActionsMenu())
        clear(alert.textFields.firstMatch)
        alert.textFields.firstMatch.typeText("Renamed in the Library")
        alert.buttons["Save"].tap()
        XCTAssertTrue(waitForRow(named: "Renamed in the Library"))

        workRow.tap()
        XCTAssertTrue(eventually { self.value(of: "titleField") == "Renamed in the Library" }, value(of: "titleField"))
    }

    func testTheMetadataEditorPassesTheAccessibilityAudit() throws {
        app = launchApp(imports: ["epub2-reflowable.epub"])
        openImportedBook("A Study in Scarlet")
        try auditMetadataEditor(sections: ["authorNameField", "isbnField"])
    }

    func testTheMetadataEditorPassesTheAccessibilityAuditAtTheLargestTextSize() throws {
        app = launchApp(imports: ["epub2-reflowable.epub"],
                        arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        openImportedBook("A Study in Scarlet")
        // Checking whether text scales resets a forced text size, so that is judged above.
        try auditMetadataEditor(sections: ["isbnField"])
    }

    // MARK: - A book's content, on iPad

    func testEditContentIsOnlyOnIPad() throws {
        app = launchApp(imports: ["epub3-calibre.epub"])
        XCTAssertTrue(emptyLibrary.waitForExistence(timeout: Self.timeout))
        app.buttons["emptyLibraryImport"].tap()
        XCTAssertTrue(eventually { self.importSummary.exists && self.importSummary.label.contains("Import Finished") })
        closeImport()
        XCTAssertTrue(waitForRow(named: "The Sign of the Four"))
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        // From the Library first, before any Work was opened since launch (QA #65).
        XCTAssertEqual(openContextMenu().buttons["Edit Content"].exists, isPad, "The context menu offers it only on iPad")
        if isPad {
            app.buttons["Edit Content"].tap()
            XCTAssertTrue(fileRow("chapter.xhtml").waitForExistence(timeout: Self.timeout), "Edit Content didn't open the files")
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(element("coverFromPhotos").waitForExistence(timeout: Self.timeout), "Back from the files isn't the details")
        } else {
            app.buttons["Rename"].firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 0, dy: -200)).tap()
            workRow.tap()
            XCTAssertTrue(element("coverFromPhotos").waitForExistence(timeout: Self.timeout))
        }
        XCTAssertTrue(scroll(to: "shareWork").exists)
        XCTAssertEqual(element("editContent").exists, isPad, "Edit Content shows only on iPad")
    }

    /// QA #65: each Edit Content from the Library edits that Work, with the details beneath it.
    func testEditContentFromTheLibraryEditsThatWorkWithItsDetails() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Content is edited on iPad")
        app = launchApp(imports: ["epub3-calibre.epub", "epub2-reflowable.epub"])
        XCTAssertTrue(emptyLibrary.waitForExistence(timeout: Self.timeout))
        app.buttons["emptyLibraryImport"].tap()
        XCTAssertTrue(eventually { self.importSummary.exists && self.importSummary.label.contains("Import Finished") })
        closeImport()
        editContentFromMenu(of: "The Sign of the Four")
        XCTAssertTrue(fileRow("chapter.xhtml").waitForExistence(timeout: Self.timeout))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        leaveBook()

        editContentFromMenu(of: "A Study in Scarlet")
        XCTAssertTrue(fileRow("toc.ncx").waitForExistence(timeout: Self.timeout), "Another Work's files opened")
        XCTAssertTrue(fileRow("cover.xhtml").exists, "Another Work's files opened")
        XCTAssertFalse(fileRow("nav.xhtml").exists, "Another Work's files opened")
        app.buttons["addFile"].tap()
        XCTAssertTrue(fileRow("untitled.xhtml").waitForExistence(timeout: Self.timeout))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(element("coverFromPhotos").waitForExistence(timeout: Self.timeout))
        XCTAssertTrue(app.buttons["undoEdit"].isEnabled, "The details don't have the files' edit")
        XCTAssertTrue(app.buttons["saveMetadata"].isEnabled, "The details don't have the files' edit")
    }

    func testFilesAreAddedRenamedMovedAndDeletedEachAsOneUndoStep() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Content is edited on iPad")
        app = launchApp(imports: ["epub3-calibre.epub"])
        openContent("The Sign of the Four")
        XCTAssertEqual(readingOrder, ["chapter.xhtml"])
        for section in ["Reading Order", "Styles", "Pictures", "Fonts", "Other"] {
            XCTAssertTrue(app.staticTexts[section].exists, "No \(section) section")
        }

        app.buttons["addFile"].tap()
        XCTAssertTrue(eventually { self.readingOrder == ["chapter.xhtml", "untitled.xhtml"] }, "\(readingOrder)")
        XCTAssertEqual(fileRow("untitled.xhtml").value as? String, "Unsaved changes")
        undo()
        XCTAssertTrue(eventually { self.readingOrder == ["chapter.xhtml"] }, "Add didn't undo as one step")
        redo()
        XCTAssertTrue(eventually { self.readingOrder == ["chapter.xhtml", "untitled.xhtml"] })

        // A new file stays open through its rename, though its item is named after it.
        fileRow("untitled.xhtml").tap()
        let text = app.textViews["fileText"]
        XCTAssertTrue(text.waitForExistence(timeout: Self.timeout))
        fileAction("Rename", on: "untitled.xhtml")
        let alert = app.alerts["Rename File"]
        XCTAssertTrue(alert.waitForExistence(timeout: Self.timeout))
        clear(alert.textFields.firstMatch)
        alert.textFields.firstMatch.typeText("notes")
        alert.buttons["Rename"].tap()
        XCTAssertTrue(eventually { self.readingOrder == ["chapter.xhtml", "notes.xhtml"] }, "\(readingOrder)")
        XCTAssertTrue(text.exists, "The renamed file closed")
        undo()
        XCTAssertTrue(eventually { self.readingOrder == ["chapter.xhtml", "untitled.xhtml"] }, "Rename didn't undo")
        redo()
        XCTAssertTrue(eventually { self.readingOrder == ["chapter.xhtml", "notes.xhtml"] })

        // Dragged above the first file.
        drag("notes.xhtml", above: "chapter.xhtml")
        XCTAssertTrue(eventually { self.readingOrder == ["notes.xhtml", "chapter.xhtml"] }, "The drag didn't move it: \(readingOrder)")
        undo()
        XCTAssertTrue(eventually { self.readingOrder == ["chapter.xhtml", "notes.xhtml"] }, "The move didn't undo")
        fileAction("Move Up", on: "notes.xhtml")
        XCTAssertTrue(eventually { self.readingOrder == ["notes.xhtml", "chapter.xhtml"] }, "Move Up didn't move it")
        undo()
        XCTAssertTrue(eventually { self.readingOrder == ["chapter.xhtml", "notes.xhtml"] })

        // Links to a file are counted before it goes.
        fileRow("chapter.xhtml").tap()
        XCTAssertTrue(eventually { (text.value as? String ?? "").contains("<html") }, "The file didn't open")
        replaceText(of: text, with: #"<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>c</title></head>"#
                    + #"<body><a href="notes.xhtml">1</a><a href="notes.xhtml#a">2</a></body></html>"#)
        fileAction("Delete", on: "notes.xhtml")
        XCTAssertTrue(app.staticTexts["Delete “notes.xhtml”?"].waitForExistence(timeout: Self.timeout), "No confirmation")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "2 links in other files")).firstMatch.exists,
                      "The confirmation doesn't count the links")
        // On iPad the confirmation is a popover, which a tap outside cancels.
        app.otherElements["PopoverDismissRegion"].firstMatch.tap()
        XCTAssertTrue(eventually { !self.app.staticTexts["Delete “notes.xhtml”?"].exists }, "The confirmation stayed")
        XCTAssertEqual(readingOrder, ["chapter.xhtml", "notes.xhtml"], "Cancelling deleted it")

        fileAction("Delete", on: "chapter.xhtml")
        XCTAssertTrue(app.staticTexts["Delete “chapter.xhtml”?"].waitForExistence(timeout: Self.timeout), "No confirmation")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "No links in other files")).firstMatch.exists,
                      "The confirmation doesn't count the links")
        app.buttons.matching(identifier: "Delete").element(boundBy: 0).tap()
        XCTAssertTrue(eventually { self.readingOrder == ["notes.xhtml"] }, "\(readingOrder)")
        undo()
        XCTAssertTrue(eventually { self.readingOrder == ["chapter.xhtml", "notes.xhtml"] }, "The delete didn't undo")
    }

    func testTypingShowsInThePreviewAndBrokenMarkupPausesIt() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Content is edited on iPad")
        app = launchApp(imports: ["epub3-calibre.epub"])
        openContent("The Sign of the Four")
        fileRow("chapter.xhtml").tap()
        let text = app.textViews["fileText"]
        XCTAssertTrue(eventually { (text.value as? String ?? "").contains("<html") }, "The file didn't open")
        let preview = app.webViews.firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: Self.timeout), "No preview beside the text")
        // The first page waits for WebKit to start its web content process, which a busy machine takes a while over.
        XCTAssertTrue(preview.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Sherlock Holmes")).firstMatch
            .waitForExistence(timeout: 4 * Self.timeout), "The preview doesn't show the page")

        let whole = Self.page("Watson arrived")
        replaceText(of: text, with: whole)
        XCTAssertTrue(preview.staticTexts["Watson arrived"].waitForExistence(timeout: 4 * Self.timeout), "Typing isn't in the preview")

        text.typeText("<")
        let paused = element("previewPaused")
        XCTAssertTrue(paused.waitForExistence(timeout: Self.timeout), "No word of the pause")
        XCTAssertEqual(paused.label, "Preview paused: line 1")
        XCTAssertTrue(preview.staticTexts["Watson arrived"].exists, "The last good page went")
        text.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(eventually { !paused.exists }, "Still paused once the markup is whole")

        // With the stylesheet open, the broken page it shows on is named.
        text.typeText("<")
        XCTAssertTrue(paused.waitForExistence(timeout: Self.timeout), "No word of the pause")
        fileRow("style.css").tap()
        XCTAssertTrue(eventually { paused.exists && paused.label == "Preview paused: chapter.xhtml, line 1" }, paused.label)

        // Once the page is whole, it stays shown, and the preview says the stylesheet's edits don't show on it.
        fileRow("chapter.xhtml").tap()
        XCTAssertTrue(eventually { (text.value as? String ?? "").hasSuffix("<") }, "The file didn't open")
        replaceText(of: text, with: whole)
        XCTAssertTrue(eventually { !paused.exists }, "Still paused once the markup is whole")
        fileRow("style.css").tap()
        XCTAssertTrue(element("previewUnused").waitForExistence(timeout: Self.timeout), "No word that no file uses the stylesheet")
        XCTAssertTrue(preview.staticTexts["Watson arrived"].exists, "The page shown went")
    }

    /// #67: the code editor numbers its lines, shows typing in the preview, marks the first mistake once typing pauses,
    /// and takes Command-Z, Shift-Command-Z and Command-S from a hardware keyboard.
    func testTheCodeEditorMarksAMistakeAndTakesTheKeyboardShortcuts() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Content is edited on iPad")
        app = launchApp(imports: ["epub3-calibre.epub"])
        openContent("The Sign of the Four")
        fileRow("chapter.xhtml").tap()
        let text = app.textViews["fileText"]
        XCTAssertTrue(eventually { (text.value as? String ?? "").contains("<html") }, "The file didn't open")
        XCTAssertTrue(app.scrollViews.staticTexts["1"].exists && app.scrollViews.staticTexts["2"].exists, "No line numbers")
        let preview = app.webViews.firstMatch
        XCTAssertTrue(preview.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Sherlock Holmes")).firstMatch
            .waitForExistence(timeout: 4 * Self.timeout), "The preview doesn't show the page")

        let whole = Self.page("Lestrade typed")
        replaceText(of: text, with: whole)
        XCTAssertTrue(preview.staticTexts["Lestrade typed"].waitForExistence(timeout: 4 * Self.timeout), "Typing isn't in the preview")
        let mistake = element("markupProblem")
        XCTAssertFalse(mistake.exists, "A mistake in whole markup")

        text.typeText("\n<")
        XCTAssertTrue(mistake.waitForExistence(timeout: Self.timeout), "No mistake marked")
        XCTAssertEqual(mistake.label, "Mistake on line 2")

        // Committed, so the undo is a step of the session's, which Redo then takes back (QA #67: not the text's own).
        XCTAssertTrue(eventually { self.app.buttons["undoEdit"].isEnabled && !self.app.buttons["redoEdit"].isEnabled })
        text.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(eventually { text.value as? String == whole }, "Command-Z didn't undo the typing: \(text.value ?? "")")
        XCTAssertTrue(eventually { !mistake.exists }, "Still marked once undone")
        XCTAssertTrue(eventually { self.app.buttons["redoEdit"].isEnabled }, "Command-Z wasn't the session's undo")
        text.typeKey("z", modifierFlags: [.command, .shift])
        XCTAssertTrue(eventually { text.value as? String == whole + "\n<" }, "Shift-Command-Z didn't redo it: \(text.value ?? "")")
        XCTAssertTrue(mistake.waitForExistence(timeout: Self.timeout), "Not marked again once redone")

        text.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(eventually { text.value as? String == whole })
        XCTAssertEqual(fileRow("chapter.xhtml").value as? String, "Unsaved changes")
        text.typeKey("s", modifierFlags: .command)
        XCTAssertTrue(eventually { self.fileRow("chapter.xhtml").value as? String != "Unsaved changes" }, "Command-S didn't save")
    }

    func testAPictureOpensReadOnlyAndAFileTypedInIsMarkedUntilSaved() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Content is edited on iPad")
        app = launchApp(imports: ["epub3-calibre.epub"])
        openContent("The Sign of the Four")
        fileRow("cover.png").tap()
        XCTAssertTrue(element("filePicture").waitForExistence(timeout: Self.timeout), "The picture didn't open")
        XCTAssertFalse(element("fileText").exists, "A picture opened as text")

        // A style sheet, so wherever the cursor lands the typing leaves nothing that stops a save.
        fileRow("style.css").tap()
        let text = app.textViews["fileText"]
        XCTAssertTrue(text.waitForExistence(timeout: Self.timeout), "The file didn't open")
        XCTAssertNotEqual(fileRow("style.css").value as? String, "Unsaved changes")
        text.tap()
        // Typed as it is: markup breaks when quotes turn curly or two hyphens a dash (QA #65).
        text.typeText(" /* \"a\" -- 'b' */")
        XCTAssertTrue(eventually { (text.value as? String ?? "").contains(" /* \"a\" -- 'b' */") }, "\(text.value ?? "")")
        XCTAssertTrue(eventually { self.fileRow("style.css").value as? String == "Unsaved changes" }, "No mark")
        XCTAssertNotEqual(fileRow("chapter.xhtml").value as? String, "Unsaved changes")
        saveAndWait()
        XCTAssertTrue(eventually { self.fileRow("style.css").value as? String != "Unsaved changes" }, "Still marked")

        // An open file stays open through a rename and its undo.
        fileRow("chapter.xhtml").tap()
        XCTAssertTrue(eventually { (text.value as? String ?? "").contains("<html") }, "The file didn't open")
        fileAction("Rename", on: "chapter.xhtml")
        let alert = app.alerts["Rename File"]
        XCTAssertTrue(alert.waitForExistence(timeout: Self.timeout))
        clear(alert.textFields.firstMatch)
        alert.textFields.firstMatch.typeText("opening")
        alert.buttons["Rename"].tap()
        XCTAssertTrue(fileRow("opening.xhtml").waitForExistence(timeout: Self.timeout))
        XCTAssertTrue(text.exists, "The renamed file closed")
        undo()
        XCTAssertTrue(fileRow("chapter.xhtml").waitForExistence(timeout: Self.timeout))
        XCTAssertTrue(text.exists, "The file closed when its rename was undone")
        // Nor does undoing a step from before it was opened close it (code review #68).
        undo()
        XCTAssertTrue(eventually { self.fileRow("style.css").value as? String == "Unsaved changes" }, "Nothing was undone")
        XCTAssertTrue(eventually { (text.value as? String ?? "").contains("<html") }, "The file closed")
        XCTAssertFalse(element("fileMissing").exists)

        // What refuses a file operation is told on this page.
        fileAction("Delete", on: "chapter.xhtml")
        XCTAssertTrue(app.alerts["The File Can’t Be Changed"].waitForExistence(timeout: Self.timeout), "No reason given")
        app.alerts.buttons["OK"].tap()

        // A file the package lists but the EPUB lacks says so (QA #68).
        fileRow("content.opf").tap()
        XCTAssertTrue(eventually { (text.value as? String ?? "").contains("</manifest>") }, "The package document didn't open")
        replaceText(of: text, with: (text.value as? String ?? "").replacingOccurrences(
            of: "</manifest>", with: "<item id=\"gone\" href=\"gone.xhtml\" media-type=\"application/xhtml+xml\"/></manifest>"))
        XCTAssertTrue(fileRow("gone.xhtml").waitForExistence(timeout: Self.timeout), "The file isn't listed")
        fileRow("gone.xhtml").tap()
        XCTAssertTrue(element("fileMissing").waitForExistence(timeout: Self.timeout), "Nothing says the file is missing")
    }

    func testTheFilesPassTheAccessibilityAudit() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Content is edited on iPad")
        app = launchApp(imports: ["epub3-calibre.epub"])
        openContent("The Sign of the Four")
        fileRow("chapter.xhtml").tap()
        XCTAssertTrue(app.textViews["fileText"].waitForExistence(timeout: Self.timeout))
        try audit()
    }

    func testTheFilesPassTheAccessibilityAuditAtTheLargestTextSize() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Content is edited on iPad")
        app = launchApp(imports: ["epub3-calibre.epub"],
                        arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        openContent("The Sign of the Four")
        // A forced text size stays as it is through an audit, so whether text scales is judged above.
        try audit(.all.subtracting(.dynamicType))
        // At these sizes a file opens on a page of its own.
        fileRow("chapter.xhtml").tap()
        XCTAssertTrue(app.textViews["fileText"].waitForExistence(timeout: Self.timeout))
        XCTAssertFalse(app.buttons["addFile"].isHittable, "The files are still beside the open one")
        // With no room beside the text, the preview is a switch away.
        XCTAssertFalse(app.webViews.firstMatch.exists, "The preview is beside the text")
        app.segmentedControls["previewSwitch"].buttons["Preview"].tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: Self.timeout), "The switch shows no preview")
        app.segmentedControls["previewSwitch"].buttons["Text"].tap()
        // Checking for clipped or unscaled text returns the text to its usual size, at which this page closes so the file
        // shows beside the others, as `testTheFilesPassTheAccessibilityAudit` audits it. The other checks see this page.
        let atThisSize = XCUIAccessibilityAuditType.all.subtracting([.dynamicType, .textClipped])
        try audit(atThisSize)
        XCTAssertTrue(app.segmentedControls["previewSwitch"].exists, "The audit closed the file's page")

        // A save this file's mistake blocks is told on its page (code review #65).
        let text = app.textViews["fileText"]
        text.tap()
        text.typeText("<")
        XCTAssertTrue(eventually { self.saveMetadata.isEnabled }, "Save is disabled")
        XCTAssertTrue(element("markupProblem").waitForExistence(timeout: Self.timeout), "The mistake isn't marked")
        assertNothingIsCutShort(element("markupProblem"))
        // Choosing the mistake leaves the preview for the text.
        app.segmentedControls["previewSwitch"].buttons["Preview"].tap()
        XCTAssertTrue(eventually { !text.exists }, "The switch shows no preview")
        saveMetadata.tap()
        let problem = element("saveProblem")
        XCTAssertTrue(problem.waitForExistence(timeout: Self.timeout), "No reason given")
        problem.tap()
        XCTAssertTrue(eventually { !problem.exists }, "The list stayed")
        XCTAssertTrue(text.exists, "The file closed")
        XCTAssertTrue(eventually { text.value(forKey: "hasKeyboardFocus") as? Bool == true }, "The text isn't ready to type in")
        saveMetadata.tap()
        XCTAssertTrue(problem.waitForExistence(timeout: Self.timeout), "No reason given")
        try audit(atThisSize)
        XCTAssertTrue(problem.exists, "The audit closed the list")
        // The check for clipped text can't run at this size.
        assertNothingIsCutShort(problem)
        assertNothingIsCutShort(element("saveProblemsHeader"))
        // Last, as it closes the file's page beneath the list.
        try audit(.textClipped)
    }

    /// At the largest text size: `element` is in the window, on lines enough for all its words.
    private func assertNothingIsCutShort(_ element: XCUIElement, line: UInt = #line) {
        let (window, frame) = (app.windows.firstMatch.frame, element.frame)
        XCTAssertTrue(window.contains(frame), "\(frame) runs out of \(window)", line: line)
        XCTAssertGreaterThan(frame.width * frame.height, CGFloat(element.label.count) * 20 * 50, "Cut short: \(element.label)", line: line)
    }

    /// #68: a word typed in a file is there after a save and a relaunch, with an edit from the form in the same save.
    func testOneSaveWritesAFilesTextAndTheFormsEditWhichSurviveARelaunch() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Content is edited on iPad")
        app = launchApp(imports: ["epub3-calibre.epub"])
        openImportedBook("The Sign of the Four")
        replaceText(of: "titleField", with: "The Sign of Four")
        scroll(to: "editContent").tap()
        fileRow("chapter.xhtml").tap()
        let text = app.textViews["fileText"]
        XCTAssertTrue(eventually { (text.value as? String ?? "").contains("<html") }, "The file didn't open")
        replaceText(of: text, with: Self.page("Lestrade typed"))
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Lestrade typed"].waitForExistence(timeout: 4 * Self.timeout),
                      "Typing isn't in the preview")
        saveAndWait()
        app.navigationBars.buttons["Details"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: Self.timeout))
        leaveBook()
        XCTAssertTrue(waitForRow(named: "The Sign of Four"), "The Library kept the old title")

        app.terminate()
        app = launchApp()
        XCTAssertTrue(waitForRow(named: "The Sign of Four"), "The form's edit wasn't saved")
        workRow.tap()
        XCTAssertTrue(element("coverFromPhotos").waitForExistence(timeout: Self.timeout))
        scroll(to: "editContent").tap()
        XCTAssertTrue(fileRow("chapter.xhtml").waitForExistence(timeout: Self.timeout))
        fileRow("chapter.xhtml").tap()
        XCTAssertTrue(eventually { (text.value as? String ?? "").contains("Lestrade typed") }, "The file's edit wasn't saved")
    }

    /// #68: a broken tag blocks Save; the sheet says where, and choosing the problem lands on its line, ready to type,
    /// from the files and from the details.
    func testABlockedSaveListsTheMistakeAndChoosingItLandsOnItsLine() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Content is edited on iPad")
        app = launchApp(imports: ["epub3-calibre.epub"])
        openContent("The Sign of the Four")
        fileRow("chapter.xhtml").tap()
        let text = app.textViews["fileText"]
        XCTAssertTrue(eventually { (text.value as? String ?? "").contains("<html") }, "The file didn't open")
        let broken = Self.page("whole\n</p\n><p>open</b>")
        replaceText(of: text, with: broken)

        // Another file is open by the time of the save.
        fileRow("style.css").tap()
        XCTAssertTrue(eventually { (text.value as? String ?? "").contains("{") }, "The stylesheet didn't open")
        saveMetadata.tap()
        let problem = element("saveProblem")
        XCTAssertTrue(problem.waitForExistence(timeout: Self.timeout), "No reason given")
        XCTAssertEqual(elements("saveProblem").count, 1)
        XCTAssertTrue(problem.label.contains("OEBPS/chapter.xhtml, line 3"), problem.label)
        XCTAssertTrue(problem.label.contains("The markup has a mistake."), problem.label)
        problem.tap()
        XCTAssertTrue(eventually { text.value as? String == broken }, "The file with the mistake didn't open")
        XCTAssertTrue(eventually { text.value(forKey: "hasKeyboardFocus") as? Bool == true }, "The text isn't ready to type in")
        // What's typed goes to the start of the line.
        text.typeText("X")
        XCTAssertTrue(eventually { (text.value as? String ?? "").contains("</p\nX><p>open") }, "\(text.value ?? "")")
        text.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertTrue(eventually { text.value as? String == broken })

        // From the details, the files open at the line.
        app.navigationBars.buttons["Details"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: Self.timeout))
        saveMetadata.tap()
        XCTAssertTrue(problem.waitForExistence(timeout: Self.timeout), "No reason given on the details")
        // Text no element stands for is judged at the largest text size, where the list fills the page: here the audit
        // also finds that of the dimmed page behind, cut off by the sheet's edges, and doesn't say where it is.
        let sheet = app.collectionViews.containing(NSPredicate(format: "identifier == %@", "saveProblem")).firstMatch.frame
        try audit(.all.subtracting(.elementDetection), scalingAbove: sheet.maxY, contrastWithin: sheet)
        problem.tap()
        XCTAssertTrue(eventually { text.exists && text.value as? String == broken }, "The files didn't open at the mistake")
        XCTAssertTrue(eventually { text.value(forKey: "hasKeyboardFocus") as? Bool == true }, "The text isn't ready to type in")

        replaceText(of: text, with: Self.page("mended"))
        saveAndWait()
        XCTAssertTrue(eventually { self.fileRow("chapter.xhtml").value as? String != "Unsaved changes" }, "The mended file wasn't saved")
    }

    /// #68: no way out of the files loses unsaved edits without asking, the list a long press on the back button opens
    /// included: it stops at the details, which ask.
    func testLeavingTheFilesWithUnsavedEditsAsksBeforeDiscardingThem() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Content is edited on iPad")
        app = launchApp(imports: ["epub3-calibre.epub"])
        openContent("The Sign of the Four")
        fileRow("style.css").tap()
        let text = app.textViews["fileText"]
        XCTAssertTrue(text.waitForExistence(timeout: Self.timeout), "The file didn't open")
        text.tap()
        text.typeText("/* a */")
        XCTAssertTrue(eventually { self.saveMetadata.isEnabled })

        // The list opens under the finger, which leaves it before it lifts: lifted there, it would choose a page.
        app.navigationBars.buttons["Details"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 1.5, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.6)))
        let listed = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", "Details", "BackButton")).firstMatch
        XCTAssertTrue(listed.waitForExistence(timeout: Self.timeout), "The long press opened no list of pages")
        XCTAssertFalse(app.buttons["Library"].exists, "The back button leads straight to the Library")
        listed.tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForExistence(timeout: Self.timeout), "Back isn't the details")

        app.buttons["backToLibrary"].tap()
        let alert = app.alerts["Discard your unsaved changes?"]
        XCTAssertTrue(alert.waitForExistence(timeout: Self.timeout), "No question")
        alert.buttons["Keep Editing"].tap()
        scroll(to: "editContent").tap()
        XCTAssertTrue(eventually { self.fileRow("style.css").value as? String == "Unsaved changes" }, "The edit went")
        app.navigationBars.buttons["Details"].firstMatch.tap()
        app.buttons["backToLibrary"].tap()
        alert.buttons["Discard Changes"].tap()
        XCTAssertTrue(workRow.waitForExistence(timeout: Self.timeout))
        workRow.tap()
        XCTAssertTrue(element("coverFromPhotos").waitForExistence(timeout: Self.timeout))
        XCTAssertFalse(saveMetadata.isEnabled, "The discarded edit is still there")
    }

    /// A whole XHTML page with one paragraph.
    private static func page(_ paragraph: String) -> String {
        #"<html xmlns="http://www.w3.org/1999/xhtml"><head><title>c</title></head><body><p>\#(paragraph)</p></body></html>"#
    }

    // MARK: - Finding metadata

    /// What a lookup of `epub2-reflowable.epub`'s ISBN finds: Open Library's recorded record, its work and a cover.
    private static let isbnHit = ["openlibrary-isbn-hit.json", "openlibrary-work.json", "p01-vertical-grid.png"]

    func testFindingByISBNAppliesOnlyTheTakenFieldsAsOneUndoableEditThatSaves() {
        // Two books, so the edit is shown to land on the one opened and not the other.
        app = launchApp(imports: ["epub3-calibre.epub", "epub2-reflowable.epub"], catalog: Self.isbnHit)
        XCTAssertTrue(emptyLibrary.waitForExistence(timeout: Self.timeout))
        app.buttons["emptyLibraryImport"].tap()
        XCTAssertTrue(eventually { self.importSummary.exists && self.importSummary.label.contains("2 imported") })
        closeImport()
        XCTAssertTrue(eventually { Set(self.workNames) == ["The Sign of the Four", "A Study in Scarlet"] }, "\(workNames)")
        work(named: "A Study in Scarlet").tap()
        XCTAssertTrue(element("coverFromPhotos").waitForExistence(timeout: Self.timeout), "The book's details never appeared")
        openFindMetadata()
        XCTAssertEqual(value(of: "lookupISBN"), "9781861972712", "The lookup starts from the book's ISBN")
        XCTAssertTrue(element("lookupPrivacy").label.contains("Open Library"), element("lookupPrivacy").label)

        // Opening the sheet finds by the book's ISBN, with no other tap.
        let candidate = element("candidate")
        XCTAssertTrue(candidate.waitForExistence(timeout: Self.timeout), "No candidate")
        for part in ["Pride and Prejudice", "Jane Austen", "Penguin Books · 2003"] {
            XCTAssertTrue(candidate.label.contains(part), "\(part) not in \(candidate.label)")
        }
        candidate.tap()

        XCTAssertTrue(element("applyLookup").waitForExistence(timeout: Self.timeout), "No review")
        // The book has every field, so nothing starts taken; the cover, which the book has too, stays as it is. In the
        // review's order:
        setTaken("take-cover", false)
        setTaken("take-title", true)
        setTaken("take-publisher", true)
        element("applyLookup").tap()

        XCTAssertTrue(element("applyLookup").waitForNonExistence(timeout: Self.timeout), "The sheet stayed open")
        XCTAssertTrue(eventually { self.value(of: "titleField") == "Pride and Prejudice" }, value(of: "titleField"))
        XCTAssertEqual(value(of: "authorNameField"), "Arthur Conan Doyle", "An untaken field changed")
        XCTAssertEqual(value(of: "publisherField"), "Penguin Books")
        XCTAssertEqual(value(of: "dateField"), "1887-11", "An untaken field changed")

        app.buttons["undoEdit"].tap()
        XCTAssertTrue(eventually { self.value(of: "publisherField") == "Ward Lock & Co" }, value(of: "publisherField"))
        XCTAssertEqual(value(of: "titleField"), "A Study in Scarlet", "One undo takes back the whole apply")
        XCTAssertFalse(app.buttons["undoEdit"].isEnabled)

        // Redone and saved, the taken fields are the EPUB's after a relaunch, and the rest are as they were.
        app.buttons["redoEdit"].tap()
        XCTAssertTrue(eventually { self.value(of: "titleField") == "Pride and Prejudice" }, value(of: "titleField"))
        saveAndWait()
        leaveBook()
        app.terminate()
        app = launchApp()
        XCTAssertTrue(eventually { Set(self.workNames) == ["The Sign of the Four", "Pride and Prejudice"] }, "\(workNames)")

        work(named: "Pride and Prejudice").tap()
        XCTAssertTrue(eventually { self.value(of: "titleField") == "Pride and Prejudice" }, value(of: "titleField"))
        XCTAssertEqual(value(of: "publisherField"), "Penguin Books")
        XCTAssertEqual(value(of: "authorNameField"), "Arthur Conan Doyle")
        XCTAssertEqual(value(of: "dateField"), "1887-11")
        XCTAssertEqual(value(of: "isbnField"), "9781861972712")
        leaveBook()

        work(named: "The Sign of the Four").tap()
        XCTAssertTrue(eventually { self.value(of: "titleField") == "The Sign of the Four" }, "The other book changed")
        XCTAssertEqual(value(of: "publisherField"), "Spencer Blackett", "The other book changed")
        XCTAssertEqual(value(of: "authorNameField"), "Arthur Conan Doyle")
        XCTAssertEqual(value(of: "dateField"), "1890-02-01T00:00:00+00:00")
    }

    func testAnISBNNoCatalogKnowsOffersOtherEditionsByNameAndAuthor() {
        app = launchApp(imports: ["epub2-reflowable.epub"],
                        catalog: ["openlibrary-isbn-no-match.json", "openlibrary-search-hit.json"])
        openImportedBook("A Study in Scarlet")
        openFindMetadata()
        XCTAssertTrue(element("lookupByName").waitForExistence(timeout: Self.timeout), "No word that the ISBN found nothing")
        XCTAssertFalse(element("lookupMessage").exists, "A fallback that found editions isn't a failure")
        XCTAssertTrue(eventually { self.elements("candidate").allElementsBoundByIndex.contains {
            $0.label.contains("ISBN 9780883017586")
        } }, "Each edition shows its own ISBN")
    }

    func testANoMatchSaysSoPlainly() {
        app = launchApp(imports: ["epub2-reflowable.epub"], catalog: ["openlibrary-isbn-no-match.json"])
        openImportedBook("A Study in Scarlet")
        openFindMetadata()
        let message = element("lookupMessage")
        XCTAssertTrue(message.waitForExistence(timeout: Self.timeout), "No message")
        XCTAssertTrue(message.label.contains("No Match"), message.label)
        XCTAssertFalse(element("candidate").exists)
    }

    func testFindMetadataAndItsReviewPassTheAccessibilityAudit() throws {
        app = launchApp(imports: ["epub2-reflowable.epub"], catalog: Self.isbnHit)
        try auditFindMetadataAndReview()
    }

    func testFindMetadataAndItsReviewPassTheAccessibilityAuditAtTheLargestTextSize() throws {
        app = launchApp(imports: ["epub2-reflowable.epub"], catalog: Self.isbnHit,
                        arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        try auditFindMetadataAndReview(atForcedTextSize: true)
    }

    // MARK: - Sharing

    func testTheFirstShareShowsTheAppleBooksGuideThenTheSavedEPUB() {
        app = launchApp(imports: ["epub2-reflowable.epub"])
        openImportedBook("A Study in Scarlet")

        app.buttons["shareWork"].tap()
        XCTAssertTrue(element("booksGuide").waitForExistence(timeout: Self.timeout), "No Apple Books guide on the first share")
        XCTAssertEqual(app.buttons["closeBooksGuide"].label, "Continue", "Closing the guide goes on to share")
        app.buttons["closeBooksGuide"].tap()
        XCTAssertTrue(waitForShareSheet(holding: "A Study in Scarlet"), "No share sheet with the EPUB")
        closeShareSheet()

        app.buttons["shareWork"].tap()
        XCTAssertTrue(waitForShareSheet(holding: "A Study in Scarlet"), "No share sheet on the second share")
        XCTAssertFalse(element("booksGuide").exists, "The guide shows only on the first share")
        closeShareSheet()

        // The guide stays reachable from the help link under the form.
        scroll(to: "booksGuideLink").tap()
        XCTAssertTrue(element("booksGuide").waitForExistence(timeout: Self.timeout), "The help link doesn't show the guide")
        XCTAssertEqual(app.buttons["closeBooksGuide"].label, "Done")
        app.buttons["closeBooksGuide"].tap()
        XCTAssertTrue(element("booksGuide").waitForNonExistence(timeout: Self.timeout))
        XCTAssertFalse(shareSheet.exists, "Closing the guide from the help link must not share")
    }

    func testSharingWithUnsavedEditsOffersToSaveFirst() {
        app = launchApp(imports: ["epub2-reflowable.epub"])
        openImportedBook("A Study in Scarlet")
        replaceText(of: "titleField", with: "A Study in Pink")

        app.buttons["shareWork"].tap()
        let alert = app.alerts["Save Before Sharing?"]
        XCTAssertTrue(alert.waitForExistence(timeout: Self.timeout), "No offer to save first")
        alert.buttons["Cancel"].tap()
        XCTAssertFalse(shareSheet.exists, "Cancel shared anyway")
        XCTAssertTrue(saveMetadata.isEnabled, "Cancel saved anyway")

        app.buttons["shareWork"].tap()
        XCTAssertTrue(alert.waitForExistence(timeout: Self.timeout))
        alert.buttons["Save and Share"].tap()
        XCTAssertTrue(element("booksGuide").waitForExistence(timeout: Self.timeout))
        XCTAssertEqual(app.buttons["closeBooksGuide"].label, "Continue")
        app.buttons["closeBooksGuide"].tap()
        XCTAssertTrue(waitForShareSheet(holding: "A Study in Pink"), "The share sheet shows '\(caption.label)', not the saved title")
        closeShareSheet()
        XCTAssertFalse(saveMetadata.isEnabled, "The edits weren't saved")

        // Edits that can't be saved can't be shared either: a blank name.
        replaceText(of: "titleField", with: "")
        app.buttons["shareWork"].tap()
        let cannot = app.alerts["Can’t Share Yet"]
        XCTAssertTrue(cannot.waitForExistence(timeout: Self.timeout), "No word on why it can't share")
        cannot.buttons["OK"].tap()
        XCTAssertFalse(shareSheet.exists, "Shared a file without the edits")
        XCTAssertFalse(element("booksGuide").exists)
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

    /// The system's share sheet.
    private var shareSheet: XCUIElement { app.otherElements["ActivityListView"] }
    /// The share sheet's header, which names the shared file.
    private var caption: XCUIElement { shareSheet.descendants(matching: .any)["LP.CaptionBar.TopCaption"] }

    /// Whether the share sheet appears with a file named from `title`, which its header shows.
    private func waitForShareSheet(holding title: String) -> Bool {
        return caption.waitForExistence(timeout: Self.timeout) && eventually { caption.label.hasPrefix(title) }
    }

    private func closeShareSheet() {
        shareSheet.descendants(matching: .any)["header.closeButton"].tap()
        XCTAssertTrue(shareSheet.waitForNonExistence(timeout: Self.timeout), "The share sheet stayed open")
    }

    private var workRows: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "workRow") }
    private var workRow: XCUIElement { workRows.firstMatch }
    /// The shown Work whose name is `name`.
    private func work(named name: String) -> XCUIElement {
        let work = workRows.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        XCTAssertTrue(work.waitForExistence(timeout: Self.timeout), "No \(name) in the Library")
        return work
    }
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
    /// EPUBs that Import EPUBs imports; `catalog` the recorded responses that answer Find Metadata's lookups.
    private func launchApp(seeded: Bool = false, imports: [String] = [], catalog: [String] = [],
                           arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-TsuzuriUITesting"] + arguments
        app.launchEnvironment = ["TSUZURI_UI_TEST_LIBRARY": libraryName, "TSUZURI_UI_TEST_SEED": seeded ? "1" : "0",
                                 "TSUZURI_UI_TEST_IMPORT": imports.joined(separator: ","),
                                 "TSUZURI_UI_TEST_CATALOG": catalog.joined(separator: ",")]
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

    private func elements(_ identifier: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: identifier)
    }
    private func element(_ identifier: String) -> XCUIElement { elements(identifier).firstMatch }
    private func value(of identifier: String) -> String {
        let element = element(identifier)
        return element.exists ? element.value as? String ?? "" : "(no \(identifier))"
    }
    private var saveMetadata: XCUIElement { app.buttons["saveMetadata"] }

    /// Imports this launch's fixture into the empty Library and opens the Work it becomes.
    private func openImportedBook(_ name: String) {
        XCTAssertTrue(emptyLibrary.waitForExistence(timeout: Self.timeout))
        app.buttons["emptyLibraryImport"].tap()
        XCTAssertTrue(eventually { self.importSummary.exists && self.importSummary.label.contains("Import Finished") })
        closeImport()
        XCTAssertTrue(waitForRow(named: name))
        workRow.tap()
        XCTAssertTrue(element("coverFromPhotos").waitForExistence(timeout: Self.timeout), "The book's details never appeared")
    }

    /// Goes back to the Library from a book without unsaved edits.
    private func leaveBook() {
        let back = app.navigationBars.buttons["Library"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: Self.timeout), "No way back to the Library")
        back.tap()
        XCTAssertTrue(workRow.waitForExistence(timeout: Self.timeout))
    }

    private func swipeBack() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
    }

    private func saveAndWait() {
        XCTAssertTrue(eventually { self.saveMetadata.isEnabled }, "Save is disabled")
        saveMetadata.tap()
        XCTAssertTrue(eventually { self.saveMetadata.exists && !self.saveMetadata.isEnabled },
                      "The save never finished. \(app.alerts.firstMatch.exists ? app.alerts.firstMatch.label : "No alert.")")
        XCTAssertFalse(app.alerts.firstMatch.exists, app.alerts.firstMatch.label)
    }

    @discardableResult
    private func scroll(to identifier: String) -> XCUIElement { scroll(to: element(identifier), named: identifier) }

    /// Scrolls the form until the element is clear of the navigation bar above and the keyboard below, whose scrolling
    /// also dismisses it. An element the form hasn't made yet is taken to be further down.
    @discardableResult
    private func scroll(to element: XCUIElement, named name: String) -> XCUIElement {
        for _ in 0..<15 {
            let top = app.navigationBars.firstMatch.frame.maxY + 8
            let keyboard = app.keyboards.firstMatch
            // The keyboard's frame leaves out the bar of suggestions drawn above its keys, about 45 points tall.
            let bottom = (keyboard.exists ? keyboard.frame.minY - 50 : app.frame.maxY) - 40
            let middle = element.exists ? element.frame.midY : .infinity
            if middle > top && middle < bottom { return element }
            if middle <= top { drag(from: top + 20, to: bottom - 20) } else { drag(from: bottom - 20, to: top + 60) }
        }
        XCTFail("Never reached \(name)")
        return element
    }

    /// Taps the field until it has the keyboard: a tap made while the form still settles from a scroll only stops it.
    private func focus(_ field: XCUIElement, at offset: CGVector) {
        for _ in 0..<3 {
            field.coordinate(withNormalizedOffset: offset).tap()
            if eventually(timeout: 5, { field.value(forKey: "hasKeyboardFocus") as? Bool == true }) { return }
        }
        XCTFail("\(field.identifier) never took the keyboard")
    }

    private func replaceText(of identifier: String, with text: String) {
        let field = scroll(to: identifier)
        let current = field.value as? String ?? ""
        // At the end of the text, whichever line that is on.
        focus(field, at: CGVector(dx: 0.98, dy: 0.95))
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count) + text)
        XCTAssertTrue(eventually { (field.value as? String ?? "") == text }, "\(identifier): \(field.value ?? "nil")")
    }

    private func type(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: Self.timeout))
        focus(scroll(to: field, named: field.identifier), at: CGVector(dx: 0.5, dy: 0.5))
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text)
    }

    /// Audits the form as it opens, then with each of `sections` at the top of the screen: the authors have what every
    /// list has, and the ISBN's section has the rest, a check, a hint and a language. Contrast is judged on its own
    /// first: together, the audit judges it while the form moves under the changing text size. That change also pushes
    /// the rows further down off the screen, which the audit reports as text that doesn't scale, so only the top half
    /// counts for that. Text that the navigation bar or the form's end hides in part has no contrast to judge, so only
    /// text wholly between them counts. The other scroll positions show it whole.
    private func auditMetadataEditor(sections: [String]) throws {
        let height = element("titleField").frame.height
        func auditScreen() throws {
            let top = app.navigationBars.firstMatch.frame.maxY
            // The form ends above the home indicator, 20 to 34 points tall.
            let shown = CGRect(x: 0, y: top, width: app.frame.width, height: app.frame.maxY - 34 - top)
            try audit(.contrast, contrastWithin: shown)
            try audit(.all.subtracting(.contrast), scalingAbove: app.frame.midY)
        }
        try auditScreen()
        XCTAssertTrue(eventually { abs(self.element("titleField").frame.height - height) < 2 },
                      "A field did not follow the text size back")
        for section in sections {
            scrollDown(toTop: section)
            try auditScreen()
        }
    }

    private func openFindMetadata() {
        scroll(to: "findMetadata").tap()
        XCTAssertTrue(element("lookupISBN").waitForExistence(timeout: Self.timeout), "Find Metadata never opened")
    }

    /// The scroll view of the sheet that holds the element named `identifier`, not the details form's behind it.
    private func sheetPage(holding identifier: String) -> XCUIElement {
        app.scrollViews.containing(NSPredicate(format: "identifier == %@", identifier)).firstMatch
    }

    /// Turns the review's switch for a field on or off, scrolling down to it.
    private func setTaken(_ identifier: String, _ taken: Bool) {
        let toggle = app.switches[identifier]
        XCTAssertTrue(toggle.waitForExistence(timeout: Self.timeout), "The review has no \(identifier)")
        for _ in 0..<10 where !(toggle.isHittable && toggle.frame.maxY < app.frame.maxY - 60) {
            sheetPage(holding: identifier).swipeUp(velocity: .slow)
        }
        XCTAssertTrue(toggle.isHittable, "Never reached \(identifier)")
        // A SwiftUI Toggle shows as a switch holding the switch itself; tapping the row's label doesn't toggle it.
        let knob = toggle.switches.firstMatch.exists ? toggle.switches.firstMatch : toggle
        for _ in 0..<3 where (toggle.value as? String == "1") != taken {
            knob.tap()
            _ = eventually(timeout: 2) { (toggle.value as? String == "1") == taken }
        }
        XCTAssertEqual(toggle.value as? String == "1", taken, "\(identifier) stayed \(toggle.value ?? "nil")")
    }

    /// Audits the Find Metadata sheet with the match it finds as it opens, then the review of that match. On iPad the
    /// sheet floats over the dimmed details form, which no one can reach while it is open, so contrast counts only
    /// within the sheet. The match must come into view: at the largest text sizes it is below the screen's edge.
    private func auditFindMetadataAndReview(atForcedTextSize: Bool = false) throws {
        openImportedBook("A Study in Scarlet")
        openFindMetadata()
        func auditSheet(_ title: String, holding identifier: String) throws {
            // Text that the navigation bar or the home indicator (20 to 34 points tall) hides in part has no contrast to
            // judge, so only text wholly between them counts.
            let (bar, page) = (app.navigationBars[title].frame, sheetPage(holding: identifier).frame)
            let sheet = CGRect(x: page.minX, y: bar.maxY, width: page.width,
                               height: min(page.maxY, app.frame.maxY - 34) - bar.maxY)
            // A forced text size stays as it is through an audit, so whether text scales is judged at the default size.
            try audit(atForcedTextSize ? .all.subtracting(.dynamicType) : .all, scalingAbove: sheet.midY,
                      contrastWithin: sheet.insetBy(dx: -1, dy: -1))
        }
        // The sheet finds by the book's ISBN as it opens. A search the user starts scrolls to its match.
        XCTAssertTrue(element("candidate").waitForExistence(timeout: Self.timeout), "No candidate")
        XCTAssertTrue(element("lookupPrivacy").isHittable, "The sheet's own search scrolled what is sent away")
        element("findByISBN").tap()
        XCTAssertTrue(eventually { self.element("candidate").isHittable }, "The match is off the screen")
        // The audit scrolls a page itself to reach what is off the screen, and then judges contrast with the frames
        // from before. From the top, where the details form's audits start too, the two agree.
        let page = sheetPage(holding: "lookupISBN")
        for _ in 0..<5 where !element("lookupPrivacy").isHittable { page.swipeDown(velocity: .fast) }
        XCTAssertTrue(eventually { self.element("lookupPrivacy").isHittable }, "Never back at the top")
        try auditSheet("Find Metadata", holding: "lookupISBN")
        element("candidate").tap()
        XCTAssertTrue(app.switches["take-title"].waitForExistence(timeout: Self.timeout), "No review")
        try auditSheet("Review", holding: "take-title")
    }

    /// Scrolls the form down to bring the element just under the navigation bar.
    private func scrollDown(toTop identifier: String) {
        let (top, bottom) = (app.navigationBars.firstMatch.frame.maxY + 90, app.frame.maxY - 80)
        for _ in 0..<20 {
            let distance = min(element(identifier).frame.minY - top, bottom - top)
            if distance <= 12 { break }
            drag(from: bottom, to: bottom - distance)
        }
        XCTAssertLessThan(element(identifier).frame.minY, bottom, "Never reached \(identifier)")
    }

    /// Scrolls the form by a drag in its margin: one that starts on a focused text field moves its cursor instead.
    private func drag(from y: CGFloat, to end: CGFloat) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let x = app.frame.maxX - 8
        origin.withOffset(CGVector(dx: x, dy: y))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: x, dy: end)), withVelocity: .slow,
                   thenHoldForDuration: 0.2)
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

    /// Opens the imported book's details, then its files.
    private func openContent(_ name: String) {
        openImportedBook(name)
        scroll(to: "editContent").tap()
        XCTAssertTrue(app.buttons["addFile"].waitForExistence(timeout: Self.timeout), "The files never appeared")
        // Done pushing: an audit or a drag while the details still slide away judges both pages.
        XCTAssertTrue(eventually { !self.app.navigationBars["Details"].exists }, "The details never left")
    }

    private func fileRow(_ name: String) -> XCUIElement { element("file-\(name)") }

    /// The reading order's files from the top of the screen down: the files above the Styles section.
    private var readingOrder: [String] {
        let styles = app.staticTexts["Styles"].frame.minY
        return app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "file-"))
            .allElementsBoundByIndex.filter { $0.exists && $0.frame.minY < styles }
            .sorted { $0.frame.minY < $1.frame.minY }.map { String($0.identifier.dropFirst("file-".count)) }
    }

    /// Types `new` in place of all of a file's text. A busy machine can lose the ⌘A, which leaves `new` in the middle of
    /// the old text, so what's there is checked and, if need be, replaced again.
    private func replaceText(of text: XCUIElement, with new: String) {
        text.tap()
        for _ in 0..<3 {
            text.typeKey("a", modifierFlags: .command)
            text.typeText(new)
            if eventually({ text.value as? String == new }) { return }
        }
        XCTFail("The text wasn't replaced: \(text.value ?? "")")
    }

    /// Drags one reading-order file above another, until it's there. The long press that lifts a file opens its context
    /// menu too, and a busy machine can miss a short, quick move and leave the menu open, or miss the lift. So the move
    /// is slow and held at its end, a menu left open is closed, and a file that didn't move is dragged again.
    private func drag(_ name: String, above other: String) {
        let menuItem = app.buttons["Add File After"]
        for _ in 0..<3 {
            fileRow(name).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 1, thenDragTo: fileRow(other).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)),
                       withVelocity: 40, thenHoldForDuration: 1.5)
            if menuItem.exists {
                // Beside the menu, over the text: a tap there only closes it.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.9)).tap()
                XCTAssertTrue(eventually { !menuItem.exists }, "The context menu stayed")
            }
            if eventually(timeout: 5, { self.fileRow(name).frame.minY < self.fileRow(other).frame.minY }) { return }
        }
    }

    /// Chooses `action` from the file's actions menu.
    private func fileAction(_ action: String, on name: String) {
        app.buttons["fileActions-\(name)"].tap()
        let button = app.buttons[action]
        XCTAssertTrue(button.waitForExistence(timeout: Self.timeout), "No \(action) in \(name)'s menu")
        button.tap()
    }

    private func undo() { app.buttons["undoEdit"].tap() }
    private func redo() { app.buttons["redoEdit"].tap() }

    /// Taps the first Work's actions button and returns the app, once its menu is showing.
    private func openActionsMenu() -> XCUIApplication {
        app.buttons["workActions"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Rename"].waitForExistence(timeout: Self.timeout), "No actions menu")
        return app
    }

    /// Chooses Edit Content in the context menu of the Work named `name`.
    private func editContentFromMenu(of name: String) {
        work(named: name).press(forDuration: 1.2)
        let edit = app.buttons["Edit Content"]
        XCTAssertTrue(edit.waitForExistence(timeout: Self.timeout), "No Edit Content in the menu")
        edit.tap()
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

    /// Empties the field. A tap can leave the cursor inside the text, which a slow simulator does more often, and then
    /// deleting stops short; so it taps the field's right end, deletes, and again until nothing is left.
    private func clear(_ field: XCUIElement) {
        for _ in 0..<3 {
            let text = field.value as? String ?? ""
            if text.isEmpty || text == field.placeholderValue { return }
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count + 2))
        }
        let left = field.value as? String ?? ""
        XCTAssertTrue(left.isEmpty || left == field.placeholderValue, "The field still holds \(left)")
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

    /// Every audit issue fails the test except three from UIKit's own controls. At the largest text sizes the audit reports
    /// the search field's prompt as clipped although the field grows to show it whole. It reports a navigation
    /// bar's text button (a sheet's Done) as not scaling with Dynamic Type, which bar buttons never do: they show the
    /// Large Content Viewer on a long press instead. And it reports the contrast of a disabled button, which is meant to
    /// look dimmed and which accessibility guidelines exempt.
    ///
    /// The audit also scrolls a tall page itself and can judge text's contrast at one scroll position while reporting it
    /// at another, which at the largest text sizes flags plain black text on the page's background. On iOS 27.3 it
    /// also flags the glass navigation bar's Done button, which shows about 20:1. So text or a button it flags is
    /// measured again as it shows now, and fails only below the 4.5:1 that WCAG asks of body text.
    private func audit(_ types: XCUIAccessibilityAuditType = .all, scalingAbove limit: CGFloat = .infinity,
                       contrastWithin shown: CGRect = .infinite) throws {
        do {
            try auditOnce(types, scalingAbove: limit, contrastWithin: shown)
        } catch let error as NSError where error.domain == "com.apple.xcode.xctest.accessibilityAudit" && error.code == -56 {
            // "Audit failed to complete in time", on a busy machine, says nothing of the app: one check at a time, each
            // has less to do.
            for type in [.contrast, .elementDetection, .hitRegion, .sufficientElementDescription, .trait, .dynamicType,
                         .textClipped] as [XCUIAccessibilityAuditType] where types.contains(type) {
                try auditOnce(type, scalingAbove: limit, contrastWithin: shown)
            }
        }
    }

    private func auditOnce(_ types: XCUIAccessibilityAuditType, scalingAbove limit: CGFloat, contrastWithin shown: CGRect) throws {
        try app.performAccessibilityAudit(for: types) { [app] issue in
            guard let element = issue.element, let app else { return false }
            switch issue.auditType {
            case .contrast:
                return element.elementType == .button && !element.isEnabled || !shown.contains(element.frame)
                    || [.staticText, .button].contains(element.elementType) && Self.contrastShown(by: element) >= 4.5
            case .textClipped: return element.elementType == .searchField
            case .dynamicType:
                return element.frame.minY > limit || element.elementType == .button
                    && (app.navigationBars.buttons.matching(NSPredicate(format: "label == %@", element.label)).firstMatch.exists
                        || app.navigationBars.allElementsBoundByIndex.contains { $0.frame.contains(element.frame) })
            default: return false
            }
        }
    }

    /// The contrast ratio, as WCAG defines it, between the darkest and the lightest pixels the element shows now: for a
    /// line of text, its letters against its background.
    private static func contrastShown(by element: XCUIElement) -> CGFloat {
        guard let image = element.screenshot().image.cgImage else { return 0 }
        let (width, height) = (image.width, image.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return 0 }
        func linear(_ channel: UInt8) -> CGFloat {
            let value = CGFloat(channel) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        var (darkest, lightest) = (CGFloat(1), CGFloat(0))
        for pixel in stride(from: 0, to: pixels.count, by: 4) {
            let luminance = 0.2126 * linear(pixels[pixel]) + 0.7152 * linear(pixels[pixel + 1])
                + 0.0722 * linear(pixels[pixel + 2])
            (darkest, lightest) = (min(darkest, luminance), max(lightest, luminance))
        }
        return (lightest + 0.05) / (darkest + 0.05)
    }
}
