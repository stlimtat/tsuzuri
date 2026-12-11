import BookLookup
import ComicStructure
import CoreGraphics
import EPUBCore
import Foundation
import Observation
import UniformTypeIdentifiers

/// One book open in the metadata editor: the form's values with undo and redo, what stops them being saved, and Save.
@MainActor @Observable
final class BookEditor {
    enum State: Equatable {
        case opening, editing
        case unavailable(BookProblem)
    }

    private(set) var state = State.opening
    var isSaving: Bool { saving != nil }
    /// The form differs from the saved EPUB in something a save would write.
    private(set) var hasUnsavedChanges = false
    /// Why EPUBCore won't take the form's values as they are.
    private(set) var refusal: BookProblem?
    /// What the user has to be told, until they have seen it.
    var notice: BookProblem?

    private let id: Work.ID
    private let library: LibraryModel
    private var book: OpenBook?
    private var history = MetadataHistory(MetadataFormValues(BookMetadata()))
    /// The saved metadata as a save of it unchanged would read back.
    private var saved = BookMetadata()
    private var isReloading = false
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
            show(try await library.openBook(id))
            library.markOpened(id)
        } catch {
            state = .unavailable(error)
        }
    }

    // MARK: Editing

    var metadata: BookMetadata { history.current.metadata }
    var canUndo: Bool { history.canUndo && !isSaving }
    var canRedo: Bool { history.canRedo && !isSaving }

    /// Makes one undoable edit. Consecutive edits that type in the same field are one, until `endTyping`.
    func edit(typingIn field: MetadataField? = nil, _ change: (inout BookMetadata) -> Void) {
        editValues(typingIn: field) { change(&$0.metadata) }
    }

    private func editValues(typingIn field: MetadataField?, _ change: (inout MetadataFormValues) -> Void) {
        var values = history.current
        change(&values)
        history.record(values, typingIn: field)
        review()
    }

    func endTyping() { history.endTyping() }

    /// Takes the review's chosen fields, as one edit that undoes whole.
    func apply(_ review: MetadataReview) {
        edit { $0 = review.applied(to: $0) }
    }

    func undo() {
        history.undo()
        review()
    }

    func redo() {
        history.redo()
        review()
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

    // MARK: Series number

    var seriesNumberText: String { history.current.seriesNumberText }
    var isSeriesNumberInvalid: Bool { history.current.isSeriesNumberInvalid }

    func setSeriesNumber(_ text: String) { editValues(typingIn: .seriesNumber) { $0.setSeriesNumber(text) } }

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
        // A save under way settles the form as it writes it: an edit made meanwhile would be neither saved nor undoable.
        // When that save finds a newer version and shows it instead, the cover still comes after, as an unsaved change:
        // the user chose it last.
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

    var coverSource: CoverSource { CoverSource(cover: metadata.cover, epub: book?.work.sources.first?.fileRef) }

    /// The form's cover scaled to fit `maxPixelSize`, or nil when the book has none the system decodes.
    func coverPicture(maxPixelSize: Int) async -> CGImage? {
        guard let document = book?.document, let cover = metadata.cover else { return nil }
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

    /// Writes the form to the Library. When it can't, the edits stay and `notice` says why.
    func save() async {
        guard canSave, let book else { return }
        let task = Task { await write(book) }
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

    private func write(_ book: OpenBook) async {
        do throws(BookProblem) {
            var edited = book
            do { try edited.document.replaceMetadata(with: metadata.forSaving) } catch { throw .init(refusal: error) }
            // Read before the save removes the EPUB that holds it.
            let replacedCover = book.document.coverItem.flatMap { item in
                (try? book.document.data(for: item)).map { (item: item, data: $0) }
            }
            let newCover = metadata.cover
            let result = try await library.save(edited)
            let savedCover = result.document.metadata.cover
            history.settle(as: result.document.metadata) { cover in
                guard case .image? = newCover else { return cover }
                if cover == newCover { return savedCover }
                // The new cover's bytes took the old one's place, so the old one is now only here.
                if let replacedCover, cover == .manifestItem(id: replacedCover.item.id), cover == savedCover {
                    let mediaType = replacedCover.item.mediaType
                    // EPUBs in the wild also use names such as image/jpg, which EPUBCore won't write.
                    return .image(replacedCover.data, mediaType: UTType(mimeType: mediaType)?.preferredMIMEType ?? mediaType)
                }
                return cover
            }
            show(result, keepingHistory: true)
        } catch {
            if error == .changedElsewhere { await reload() } else { notice = error }
        }
    }

    // MARK: Changes from elsewhere

    /// Call when the Library's Works changed: brings in another device's version of this one.
    func libraryChanged() async {
        if isReloading { changedWhileReloading = true }
        guard let book, !isSaving, !isReloading, library.isLoaded else { return }
        guard let work = library.work(id) else {
            report(.deleted)
            return
        }
        if work != book.work { await reload() }
    }

    /// Shows the Library's version of the book and clears undo, which belonged to the version it replaces. Unsaved
    /// edits go too, and `notice` says so: the other device's version wins. A failure to bring in a version after it
    /// doesn't replace that notice while the user hasn't seen it.
    private func reload() async {
        guard book != nil, !isReloading else { return }
        isReloading = true
        defer { isReloading = false }
        var discarded = false
        do throws(BookProblem) {
            repeat {
                changedWhileReloading = false
                let newer = try await library.openBook(id)
                let discarding = hasUnsavedChanges
                show(newer)
                if discarding {
                    discarded = true
                    notice = .changedElsewhere
                }
            } while changedWhileReloading && library.work(id) != book?.work
        } catch {
            // Edits a pass discarded were reported then. Edits made since are still on screen, so say why the version
            // after them isn't.
            if !discarded || hasUnsavedChanges { report(error) }
        }
    }

    /// Tells the user about `problem`, unless they haven't yet seen that their edits were discarded: that notice stays,
    /// and Save meets the problem again.
    private func report(_ problem: BookProblem) {
        let discardUnseen = notice == .changedElsewhere
        if !discardUnseen { notice = problem }
    }

    private func show(_ opened: OpenBook, keepingHistory: Bool = false) {
        book = opened
        saved = (try? Self.applying(opened.document.metadata, to: opened.document)) ?? opened.document.metadata
        if !keepingHistory { history = MetadataHistory(MetadataFormValues(opened.document.metadata)) }
        state = .editing
        review()
    }

    /// Asks EPUBCore what saving the form would write, and whether it would.
    private func review() {
        guard let document = book?.document else { return }
        do throws(EPUBError) {
            hasUnsavedChanges = try Self.applying(metadata, to: document) != saved || isSeriesNumberInvalid
            refusal = nil
        } catch {
            hasUnsavedChanges = true
            refusal = BookProblem(refusal: error)
        }
    }

    /// `metadata` as the book would read back once saved with it.
    private static func applying(_ metadata: BookMetadata, to document: EPUBDocument) throws(EPUBError) -> BookMetadata {
        var document = document
        try document.replaceMetadata(with: metadata.forSaving)
        return document.metadata
    }
}

extension BookMetadata {
    /// Without the ISBNs whose field is empty, and the rest without spaces around them.
    fileprivate var forSaving: BookMetadata {
        var metadata = self
        metadata.identifiers = identifiers.compactMap { identifier in
            guard identifier.isISBN else { return identifier }
            var identifier = identifier
            identifier.isbnText = identifier.isbnText.trimmingCharacters(in: .whitespacesAndNewlines)
            return identifier.isbnText.isEmpty ? nil : identifier
        }
        return metadata
    }
}

extension BookMetadata.Identifier {
    private static let isbnPrefix = "urn:isbn:"

    /// The ISBN itself. Setting it keeps the `urn:isbn:` form of an identifier written that way.
    var isbnText: String {
        get { value.lowercased().hasPrefix(Self.isbnPrefix) ? String(value.dropFirst(Self.isbnPrefix.count)) : value }
        set { value = value.prefix(value.count - isbnText.count) + newValue }
    }
}
