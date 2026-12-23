import BookLookup
import ComicStructure
import ContentEditor
import CoreGraphics
import EPUBCore
import Foundation
import Observation
import UniformTypeIdentifiers

/// One book open for editing: its editing session, which holds the edits and their undo, what stops them being saved,
/// Save, and versions from other devices.
@MainActor @Observable
final class BookEditor {
    enum State: Equatable {
        case opening, editing
        case unavailable(BookProblem)
    }

    private(set) var state = State.opening
    var isSaving: Bool { saving != nil }
    /// The edits differ from the saved EPUB in something a save would write.
    var hasUnsavedChanges: Bool { session?.hasUnsavedChanges ?? false }
    /// Why EPUBCore won't take the form's values as they are.
    var refusal: BookProblem? { session?.refusal.map(BookProblem.init(refusal:)) }
    /// What the user has to be told, until they have seen it.
    var notice: BookProblem?
    /// What blocked the last Save, listed until the user closes the list or chooses one to go to.
    var saveProblems: [SaveProblem] = []

    /// A line of a file, 1-based.
    struct Landing: Equatable {
        let path: String
        let line: Int
    }
    /// Where the files' page is to open the text, until it has.
    private(set) var landing: Landing?
    /// A version of the Work from another device replaced the one these edits were made to. With unsaved edits, saving
    /// keeps it as a conflict copy; without, it comes in once typing in a field ends.
    private(set) var newerVersion: Work?
    /// The user was told of `newerVersion`.
    private var toldOfNewerVersion = false
    /// A newer version waits while there are unsaved edits, which a save writes beside it.
    var isBehindWithEdits: Bool { newerVersion != nil && hasUnsavedChanges }

    let id: Work.ID
    private let library: LibraryModel
    /// The Work as the session's EPUB was opened or last saved.
    private var work: Work?
    private(set) var session: BookEditingSession?
    private(set) var isReloading = false
    /// The Library's Works changed while a reload was reading the book, so what it shows may be older already.
    private var changedWhileReloading = false

    init(_ id: Work.ID, in library: LibraryModel) {
        self.id = id
        self.library = library
    }

    func open() async {
        guard state != .editing else { return }
        state = .opening
        do {
            show(try await openSession())
            library.markOpened(id)
        } catch {
            state = .unavailable(error)
        }
    }

    // MARK: Editing

    var metadata: BookMetadata { session?.metadata ?? BookMetadata() }
    var canUndo: Bool { (session?.canUndo ?? false) && !isSaving }
    /// The book is as an undo or redo left it, not as a change made since.
    var isFromUndoOrRedo: Bool { session?.isFromUndoOrRedo ?? false }
    var canRedo: Bool { (session?.canRedo ?? false) && !isSaving }

    /// Makes one undoable edit. Consecutive edits that type in the same field are one, until `endTyping`.
    func edit(typingIn field: MetadataField? = nil, _ change: (inout BookMetadata) -> Void) {
        changeSession { $0.edit(typingIn: field) { change(&$0.metadata) } }
    }

    func endTyping() {
        changeSession { $0.endTyping() }
    }

    /// Takes the review's chosen fields, as one edit that undoes whole.
    func apply(_ review: MetadataReview) {
        edit { $0 = review.applied(to: $0) }
    }

    func undo() {
        guard !isSaving else { return }
        changeSession { $0.undo() }
    }

    func redo() {
        guard !isSaving else { return }
        changeSession { $0.redo() }
    }

    // MARK: Files

    /// The book's files as the file browser lists them.
    var files: BookFiles { session.map { BookFiles($0.document) } ?? .empty }

    func fileHasUnsavedChanges(_ path: String) -> Bool { session?.fileHasUnsavedChanges(path) ?? false }

    /// Opens the file at `path` for editing, if it isn't, and returns it; nil when the book has no such file.
    @discardableResult
    func openText(_ path: String) -> TextBuffer? { session?.buffer(path) }

    /// The live preview of the session's pages; a new one when a reload replaces the session.
    var preview: BookPreview? {
        guard let session else { return nil }
        if let previewing, previewing.session === session { return previewing.preview }
        let preview = BookPreview(session: session)
        previewing = (session, preview)
        return preview
    }
    @ObservationIgnored private var previewing: (session: BookEditingSession, preview: BookPreview)?

    /// The file at `path` as shown, once `openText` opened it; nil before, without opening it.
    func openedText(_ path: String) -> TextBuffer? { session?.isOpen(path) == true ? session?.buffer(path) : nil }

    /// The file at `path` is in the EPUB but not open yet.
    func isClosed(_ path: String) -> Bool { openedText(path) == nil && contents(of: path) != nil }

    /// Shows `text` as the file's; it becomes an undo step once typing pauses.
    func type(_ text: String, in path: String) {
        guard !isSaving else { return }
        changeSession { $0.type(text, in: path) }
    }

    /// The first problem in the markup of the open file at `path`, with typing not yet committed; nil when there is none.
    func markupProblem(in path: String) -> SaveProblem? { session?.markupProblem(in: path) }

    /// Asks the files' page for the line `problem` is on.
    func goTo(_ problem: SaveProblem) {
        saveProblems = []
        landing = Landing(path: problem.path, line: problem.line)
    }

    /// Opens the file `landing` names and returns its path; nil when there is none. The text then goes to the line, but a
    /// file that can't be edited has no cursor to put there, so it is done with.
    func openLanding() -> String? {
        guard let path = landing?.path else { return nil }
        if openText(path).map({ $0.readOnlyReason != nil }) ?? true { landing = nil }
        return path
    }

    /// The text is open at `landing`, so opening the file again leaves the cursor alone.
    func landed() { landing = nil }

    /// The bytes of the file at `path` in the book as edited.
    func contents(of path: String) -> Data? { try? session?.document.contents(of: path) }

    /// Adds a blank file after `file` in the reading order, as one undo step. Returns it, or nil when the book refuses,
    /// and then `notice` says why.
    func addFile(after file: BookFiles.File) -> BookFiles.File? {
        changeFiles(file) { document, item throws(EPUBError) in try document.addSpineItem(after: item) }
    }

    /// Renames `file` to `name` without the spaces around it, its extension kept, as one undo step. Returns it renamed, or nil when the book refuses,
    /// and then `notice` says why.
    func renameFile(_ file: BookFiles.File, to name: String) -> BookFiles.File? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return changeFiles(file) { document, item throws(EPUBError) in try document.renameSpineItem(item, to: name) }
    }

    /// Moves `file` to `position` in the reading order, counted without it, as one undo step.
    func moveFile(_ file: BookFiles.File, to position: Int) {
        _ = changeFiles(file) { document, item throws(EPUBError) in
            try document.moveSpineItem(item, to: position)
            return item
        }
    }

    /// How many links in other files deleting `file` would break; nil when it can't be deleted, and then `notice` says
    /// why.
    func linksBrokenByDeleting(_ file: BookFiles.File) -> Int? {
        guard let session, let item = file.spineItem, !isSaving else { return nil }
        do throws(EPUBError) {
            return try session.linksBrokenByDeleting(item).count
        } catch {
            notice = .fileNotChanged(FileRefusal(error))
            return nil
        }
    }

    /// Deletes `file` from the book, as one undo step.
    func deleteFile(_ file: BookFiles.File) {
        _ = changeFiles(file) { document, item throws(EPUBError) in
            try document.deleteSpineItem(item)
            return item
        }
    }

    /// Makes one file operation on the reading-order file `file`, unless a save is under way. Returns the file the
    /// operation gives back as the browser now lists it, or nil when the book refused, and then `notice` says why.
    private func changeFiles(_ file: BookFiles.File,
                             _ operation: (inout EPUBDocument, SpineItem) throws(EPUBError) -> SpineItem) -> BookFiles.File? {
        guard let item = file.spineItem, !isSaving else { return nil }
        var result: SpineItem?
        changeSession { session in
            do throws(EPUBError) {
                result = try session.change { document throws(EPUBError) in try operation(&document, item) }
            } catch {
                notice = .fileNotChanged(FileRefusal(error))
            }
        }
        return result.flatMap { files.file(for: $0) }
    }

    // MARK: ISBNs

    enum ISBNCheck { case blank, valid, invalid }

    /// An ISBN field of the form: each identifier that is an ISBN, or one empty field when the book has none.
    struct ISBNEntry: Identifiable, Equatable {
        /// Its place among the book's identifiers.
        let index: Int
        let text: String
        var id: Int { index }

        var check: ISBNCheck {
            if text.allSatisfy(\.isWhitespace) { return .blank }
            return ISBN(text) == nil ? .invalid : .valid
        }
    }

    var isbnEntries: [ISBNEntry] {
        let entries = metadata.identifiers.indices.filter { metadata.identifiers[$0].isISBN }
            .map { ISBNEntry(index: $0, text: metadata.identifiers[$0].isbnText) }
        return entries.isEmpty ? [ISBNEntry(index: metadata.identifiers.count, text: "")] : entries
    }

    func setISBN(_ text: String, at index: Int) {
        edit(typingIn: .isbn(index)) {
            if $0.identifiers.indices.contains(index) {
                $0.identifiers[index].isbnText = text
            } else if !text.isEmpty {
                $0.identifiers.append(.init(value: text, scheme: "ISBN"))
            }
        }
    }

    /// An ISBN the user typed is wrong. One that was wrong in the EPUB already is left for them to fix or not.
    private var hasMistypedISBN: Bool {
        isbnEntries.contains { $0.check == .invalid && !saved.identifiers.contains(metadata.identifiers[$0.index]) }
    }

    /// The metadata as last saved, as the book reads it back.
    private var saved: BookMetadata { session?.savedMetadata ?? BookMetadata() }

    // MARK: Series number

    var seriesNumberText: String { session?.form.seriesNumberText ?? "" }
    var isSeriesNumberInvalid: Bool { session?.form.isSeriesNumberInvalid ?? false }

    func setSeriesNumber(_ text: String) {
        changeSession { $0.edit(typingIn: .seriesNumber) { $0.setSeriesNumber(text) } }
    }

    // MARK: Cover

    /// The longest side of a cover the user chooses, in pixels.
    nonisolated static let maxCoverPixelSize = 4096

    /// Makes the picture in `data` the cover. It is re-encoded, so a photo's location and other details stay out of the
    /// EPUB.
    func setCover(_ data: Data) async {
        let jpeg = await Task.detached { Picture.jpeg(data, maxPixelSize: Self.maxCoverPixelSize) }.value
        guard let jpeg else {
            notice = .invalidCover
            return
        }
        // After a save under way, so the cover is a change of its own: the user chose it last.
        await saving?.value
        edit { $0.cover = .image(jpeg, mediaType: UTType.jpeg.preferredMIMEType!) }
    }

    /// Makes the picture in `file`, chosen in the Files picker, the cover.
    func setCover(fromFile file: URL) async {
        let data = await Task.detached { () -> Data? in
            guard let copy = ChosenFile.copy(file, as: "picture") else { return nil }
            defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
            return try? Data(contentsOf: copy)
        }.value
        await setCover(data ?? Data())
    }

    /// What `coverPicture` draws: the form's cover, and the EPUB that holds it where it isn't a new one.
    struct CoverSource: Equatable {
        let cover: BookMetadata.CoverImage?
        let epub: FileRef?
    }

    var coverSource: CoverSource { CoverSource(cover: metadata.cover, epub: work?.sources.first?.fileRef) }

    /// The form's cover scaled to fit `maxPixelSize`, or nil when the book has none the system decodes.
    func coverPicture(maxPixelSize: Int) async -> CGImage? {
        guard let document = session?.document, let cover = metadata.cover else { return nil }
        return await Task.detached {
            switch cover {
            case let .image(data, _): return Picture.picture(data, maxPixelSize: maxPixelSize)
            case let .manifestItem(id):
                return document.manifest.first { $0.id == id }.flatMap { try? document.data(for: $0) }
                    .flatMap { Picture.picture($0, maxPixelSize: maxPixelSize) }
            }
        }.value
    }

    // MARK: Saving

    var isTitleBlank: Bool { (metadata.title ?? "").allSatisfy(\.isWhitespace) }

    /// The edits leave the book without a language, which every EPUB has to state. One that never did is left for the
    /// user to fix or not.
    var isMissingLanguage: Bool { metadata.languages.isEmpty && !saved.languages.isEmpty }

    var canSave: Bool {
        state == .editing && !isSaving && hasUnsavedChanges && !isTitleBlank && !isMissingLanguage && !hasMistypedISBN
            && !isSeriesNumberInvalid && refusal == nil
    }

    /// The save under way, which edits that finish late wait for.
    private var saving: Task<Void, Never>?

    /// Writes the edits to the Library. When it can't, they stay, and `saveProblems` lists what to fix or `notice` says
    /// why.
    func save() async {
        guard canSave, let session, let work, let version = session.versionToSave() else { return }
        let task = Task { await write(version, of: work, in: session) }
        saving = task
        await task.value
        saving = nil
    }

    // MARK: Sharing

    var canShare: Bool { state == .editing && !isSaving && !isSharing }
    /// A copy to share is being made, which can take a while when the EPUB has to be downloaded first.
    private(set) var isSharing = false

    /// A temporary copy of the saved EPUB to share; nil while there are unsaved edits, which the copy wouldn't have,
    /// while another share is under way, or when it can't be made, and then `notice` says why.
    func shareCopy() async -> URL? {
        guard canShare, !hasUnsavedChanges else { return nil }
        isSharing = true
        defer { isSharing = false }
        do throws(BookProblem) {
            return try await library.shareCopy(of: id)
        } catch {
            notice = error
            return nil
        }
    }

    /// Saves the edits, then shares the EPUB as saved; nil when the edits can't be saved.
    func saveAndShareCopy() async -> URL? {
        await save()
        return await shareCopy()
    }

    private func write(_ version: BookEditingSession.SavedVersion, of work: Work, in session: BookEditingSession) async {
        do throws(BookProblem) {
            let result = try await library.save(OpenBook(work: work, document: version.document), replacing: newerVersion)
            session.saved(version, as: result.work.sources[0].fileRef)
            self.work = result.work
            newerVersion = nil
            toldOfNewerVersion = false
        } catch {
            if case .saveBlocked(let problems) = error {
                saveProblems = problems
                return
            }
            guard error == .changedElsewhere else {
                notice = error
                return
            }
            // A version the Library screen hasn't heard of yet: read it, so the next Save keeps it as a conflict copy. The
            // user is told each time, as this Save did nothing.
            try? await library.reload()
            if let current = library.work(id), current != work { fallBehind(current) }
            notice = error
        }
    }

    // MARK: Changes from elsewhere

    /// Call when the Library's Works changed: brings in another device's version of this one, unless that would lose
    /// unsaved edits, which stay, and the user is told.
    func libraryChanged() async {
        if isReloading { changedWhileReloading = true }
        guard let work, !isSaving, !isReloading, library.isLoaded else { return }
        guard let current = library.work(id) else {
            notice = .deleted
            return
        }
        guard current != work else { return }
        if hasUnsavedChanges {
            fallBehind(current)
        } else if session?.isTypingInAField == true {
            // Nothing would be lost, but the form doesn't change under the user's typing: it waits for `endTyping`.
            newerVersion = current
        } else {
            await reload()
        }
    }

    /// Keeps the unsaved edits over `current`, a version from elsewhere, and tells the user the first time.
    private func fallBehind(_ current: Work) {
        newerVersion = current
        tellOfNewerVersion()
    }

    private func tellOfNewerVersion() {
        guard !toldOfNewerVersion else { return }
        notice = .changedElsewhere
        toldOfNewerVersion = true
    }

    /// Makes a change in the session, then follows a newer version that waits.
    private func changeSession(_ change: (BookEditingSession) -> Void) {
        guard let session else { return }
        change(session)
        followNewerVersion()
    }

    /// After an edit while a newer version waits: brings it in once the edits have gone back to the saved book, by undo
    /// or by typing, and the user isn't typing in a field; or tells the user of it once there are edits to keep.
    private func followNewerVersion() {
        guard newerVersion != nil, !isReloading else { return }
        if hasUnsavedChanges {
            tellOfNewerVersion()
        } else if session?.isTypingInAField != true {
            Task { await reload() }
        }
    }

    /// Opens the Library's version of the book in a new session, which clears undo: it belonged to the version that
    /// one replaces. Edits made while it opens keep the session they were made in.
    private func reload() async {
        guard session != nil, !isReloading else { return }
        isReloading = true
        defer { isReloading = false }
        do throws(BookProblem) {
            repeat {
                changedWhileReloading = false
                let newer = try await openSession()
                guard !hasUnsavedChanges else {
                    if newer.work != work { fallBehind(newer.work) }
                    return
                }
                show(newer)
            } while changedWhileReloading && library.work(id) != work
        } catch {
            notice = error
        }
    }

    /// A version of the Work, and a session on a copy of its EPUB.
    private struct OpenedSession {
        let work: Work
        let session: BookEditingSession
    }

    private func openSession() async throws(BookProblem) -> OpenedSession {
        let (work, file) = try await library.editingCopy(of: id)
        let directory = file.deletingLastPathComponent()
        do {
            let document = try EPUBDocument(contentsOf: file)
            return OpenedSession(work: work,
                                 session: BookEditingSession(document: document, base: work.sources[0].fileRef, owning: directory))
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw .damaged
        }
    }

    private func show(_ opened: OpenedSession) {
        work = opened.work
        // The files open stay open, in the version shown now.
        for path in session?.openPaths ?? [] { _ = opened.session.buffer(path) }
        session = opened.session
        newerVersion = nil
        toldOfNewerVersion = false
        state = .editing
    }
}
