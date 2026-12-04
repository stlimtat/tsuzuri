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
    private(set) var isSaving = false
    /// The form differs from the saved EPUB in something a save would write.
    private(set) var hasUnsavedChanges = false
    /// Why EPUBCore won't take the form's values as they are.
    private(set) var refusal: BookProblem?
    /// What the user has to be told, until they have seen it.
    var notice: BookProblem?

    private let id: Work.ID
    private let library: LibraryModel
    private var book: OpenBook?
    private var history = MetadataHistory(BookMetadata())
    /// The saved metadata as a save of it unchanged would read back.
    private var saved = BookMetadata()
    private var isReloading = false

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

    var metadata: BookMetadata { history.current }
    var canUndo: Bool { history.canUndo && !isSaving }
    var canRedo: Bool { history.canRedo && !isSaving }

    /// Makes one undoable edit. Consecutive edits that type in the same field are one, until `endTyping`.
    func edit(typingIn field: MetadataField? = nil, _ change: (inout BookMetadata) -> Void) {
        var metadata = history.current
        change(&metadata)
        history.record(metadata, typingIn: field)
        review()
    }

    func endTyping() { history.endTyping() }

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

    /// What the series number's field shows: what was typed, such as "2.", for as long as it stands for the book's number.
    private(set) var seriesNumberText = ""

    /// The text isn't a number. The form then has no number, so it is what stops the save.
    var isSeriesNumberInvalid: Bool { !SeriesNumber.isTypable(seriesNumberText) && metadata.series?.number == nil }

    func setSeriesNumber(_ text: String) {
        seriesNumberText = text
        let number = Self.seriesNumber(text)
        if number != metadata.series?.number { edit(typingIn: .seriesNumber) { $0.series?.number = number } }
    }

    private static func seriesNumber(_ text: String) -> Decimal? {
        SeriesNumber.isTypable(text) ? SeriesNumber.value(text) : nil
    }

    // MARK: Cover

    /// The longest side of a cover the user chooses, in pixels.
    nonisolated static let maxCoverPixelSize = 4096

    /// Makes the picture in `data` the cover. It is re-encoded, so a photo's location and other details stay out of the
    /// EPUB.
    func setCover(_ data: Data) async {
        let jpeg = await Task.detached { BookImporter.jpeg(data, maxPixelSize: Self.maxCoverPixelSize) }.value
        guard let jpeg else {
            notice = .invalidCover
            return
        }
        edit { $0.cover = .image(jpeg, mediaType: UTType.jpeg.preferredMIMEType!) }
    }

    /// Makes the picture in `file`, chosen in the Files picker, the cover.
    func setCover(fromFile file: URL) async {
        let data = await Task.detached { () -> Data? in
            guard let copy = try? BookImporter.copy(file) else { return nil }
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
            case let .image(data, _): return BookImporter.picture(data, maxPixelSize: maxPixelSize)
            case let .manifestItem(id):
                return document.manifest.first { $0.id == id }.flatMap { try? document.data(for: $0) }
                    .flatMap { BookImporter.picture($0, maxPixelSize: maxPixelSize) }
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

    /// Writes the form to the Library. When it can't, the edits stay and `notice` says why.
    func save() async {
        guard canSave, let book else { return }
        isSaving = true
        defer { isSaving = false }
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
        guard let book, !isSaving, !isReloading, library.isLoaded else { return }
        guard let work = library.works.first(where: { $0.id == id }) else {
            notice = .deleted
            return
        }
        if work != book.work { await reload() }
    }

    /// Shows the Library's version of the book and clears undo, which belonged to the version it replaces. The fields
    /// with unsaved edits keep them.
    private func reload() async {
        guard let old = book, !isReloading else { return }
        isReloading = true
        defer { isReloading = false }
        do throws(BookProblem) {
            let newer = try await library.openBook(id)
            guard hasUnsavedChanges else { return show(newer) }
            let edits = old.document.metadata.rebase(metadata, onto: newer.document.metadata)
            show(newer, edits: edits)
            notice = .changedElsewhere
        } catch {
            notice = error
        }
    }

    private func show(_ opened: OpenBook, edits: BookMetadata? = nil, keepingHistory: Bool = false) {
        book = opened
        saved = (try? Self.applying(opened.document.metadata, to: opened.document)) ?? opened.document.metadata
        if !keepingHistory { history = MetadataHistory(edits ?? opened.document.metadata) }
        state = .editing
        review()
    }

    /// Asks EPUBCore what saving the form would write, and whether it would.
    private func review() {
        if metadata.series == nil || Self.seriesNumber(seriesNumberText) != metadata.series?.number {
            seriesNumberText = SeriesNumber.text(metadata.series?.number)
        }
        guard let document = book?.document else { return }
        do throws(EPUBError) {
            hasUnsavedChanges = try Self.applying(metadata, to: document) != saved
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
    fileprivate var isbnText: String {
        get { value.lowercased().hasPrefix(Self.isbnPrefix) ? String(value.dropFirst(Self.isbnPrefix.count)) : value }
        set { value = value.prefix(value.count - isbnText.count) + newValue }
    }
}
