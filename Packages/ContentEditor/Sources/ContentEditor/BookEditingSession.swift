import ComicStructure
import EPUBCore
import Foundation
import Observation

/// One open book's edits: its EPUB as a working copy, the metadata form, the text of files open for editing, and one
/// undo stack over all of them. Metadata edits, file operations and committed typing are steps on that stack in the
/// order they were made; each file's typing also has an undo of its own, which switching files doesn't lose. The session
/// lives in memory while the book is open: closing the book or relaunching the app ends it.
@MainActor @Observable
public final class BookEditingSession {
    /// Everything a step changes, kept whole so undo puts back exactly what was there.
    struct State {
        var document: EPUBDocument
        var form: MetadataFormValues
        /// Why the document doesn't hold the form's metadata: EPUBCore refused it.
        var refusal: EPUBError?
        /// Open files, by path.
        var buffers: [String: TextBuffer] = [:]
        /// Which change to the files, other than metadata, the document holds: a new value for each.
        var content = 0

        /// Without typing not yet committed, which belongs to no step.
        var committed: State {
            var state = self
            for path in buffers.keys { state.buffers[path]?.text = buffers[path]!.committed }
            return state
        }
    }

    private var state: State
    private var past: [State] = []
    private var future: [State] = []
    /// The metadata field being typed in: what is typed there until `endTyping` is one step.
    private var typingField: MetadataField?
    private var nextContent = 1

    /// The file the book was opened from, or last saved as.
    public private(set) var base: FileRef
    /// The metadata as last saved, as the book reads it back.
    public private(set) var savedMetadata: BookMetadata
    private var savedContent = 0

    /// How long typing waits after the last keystroke before it becomes a step.
    public static let typingPause = Duration.milliseconds(300)
    private let wait: @Sendable (Duration) async throws -> Void
    private var pendingCommit: Task<Void, Never>?
    /// The directory of the EPUB the document reads unchanged files from, which the session removes when it ends.
    private let directory: URL?

    /// Edits `document`, opened from `base`. When `owning` is given, the session removes that directory when it ends:
    /// every step's document reads from the file there, so it has to outlast the steps, also across a save.
    public init(document: EPUBDocument, base: FileRef, owning directory: URL? = nil,
                wait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        state = State(document: document, form: MetadataFormValues(document.metadata))
        self.base = base
        self.directory = directory
        self.wait = wait
        savedMetadata = Self.asSaved(document.metadata, in: document)
    }

    isolated deinit {
        pendingCommit?.cancel()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: The book

    /// The working copy, with every committed step.
    public var document: EPUBDocument { state.document }
    public var form: MetadataFormValues { state.form }
    public var metadata: BookMetadata { state.form.metadata }
    public var refusal: EPUBError? { state.refusal }

    public var canUndo: Bool { !past.isEmpty || hasUncommittedText }
    public var canRedo: Bool { !future.isEmpty && !hasUncommittedText }

    /// The book differs from the saved EPUB in something a save would write, or holds typing not yet committed.
    public var hasUnsavedChanges: Bool {
        state.refusal != nil || state.form.isSeriesNumberInvalid || state.content != savedContent || hasUncommittedText
            || Self.asSaved(state.document.metadata, in: state.document) != savedMetadata
    }

    public func undo() {
        commitTyping()
        guard let previous = past.popLast() else { return }
        future.append(state)
        state = previous
        typingField = nil
    }

    public func redo() {
        commitTyping()
        guard let next = future.popLast() else { return }
        past.append(state)
        state = next
        typingField = nil
    }

    // MARK: Metadata

    /// Makes one undoable edit to the form. Consecutive edits that type in the same field are one, until `endTyping`.
    public func edit(typingIn field: MetadataField? = nil, _ change: (inout MetadataFormValues) -> Void) {
        commitTyping()
        var values = state.form
        change(&values)
        guard values != state.form else { return }
        var next = state
        next.form = values
        do throws(EPUBError) {
            try next.document.replaceMetadata(with: values.metadata.forSaving)
            next.refusal = nil
        } catch {
            next.refusal = error
        }
        reloadChangedBuffers(in: &next, paths: [next.document.packagePath])
        let continuesTyping = field != nil && field == typingField && !past.isEmpty
        push(next, replacingLast: continuesTyping)
        typingField = field
    }

    public func endTyping() { typingField = nil }

    // MARK: File operations

    /// Makes one undoable change to the book's files, such as moving, adding, renaming or deleting a file in the
    /// reading order. Open files it rewrites show the new text and lose their typing undo; open files it removes close.
    @discardableResult
    public func change<T, E: Error>(_ operation: (inout EPUBDocument) throws(E) -> T) throws(E) -> T {
        commitTyping()
        var next = state
        let result = try operation(&next.document)
        if next.document.metadata != state.document.metadata { next.form = MetadataFormValues(next.document.metadata) }
        next.content = newContent()
        reloadChangedBuffers(in: &next, paths: Array(next.buffers.keys))
        push(next)
        return result
    }

    // MARK: Text

    /// The file at `path` open for editing, opening it if it isn't. Nil when the book has no such file.
    public func buffer(_ path: String) -> TextBuffer? {
        if let buffer = state.buffers[path] { return buffer }
        guard let bytes = try? state.document.contents(of: path) else { return nil }
        let buffer = TextBuffer(path: path, bytes: bytes, editable: isEditable(path))
        state.buffers[path] = buffer
        return buffer
    }

    /// Shows `text` as the file's, and commits it as a step once typing has paused for `typingPause`.
    public func type(_ text: String, in path: String) {
        guard let buffer = buffer(path), !buffer.isReadOnly else { return }
        state.buffers[path]?.text = text
        pendingCommit?.cancel()
        pendingCommit = Task { [wait] in
            do { try await wait(Self.typingPause) } catch { return }
            guard !Task.isCancelled else { return }
            self.commitTyping()
        }
    }

    /// Typing shown in any file but not yet a step.
    public var hasUncommittedText: Bool { state.buffers.values.contains(where: \.hasUncommittedText) }

    /// Makes typing not yet committed a step now. Every other step, and saving, does this first.
    public func commitTyping() {
        pendingCommit?.cancel()
        pendingCommit = nil
        for path in state.buffers.keys.sorted() where state.buffers[path]!.hasUncommittedText {
            let buffer = state.buffers[path]!
            setCommitted(buffer.text, of: path, typing: .commit)
        }
    }

    public func canUndoTyping(in path: String) -> Bool { state.buffers[path]?.canUndoTyping ?? false }
    public func canRedoTyping(in path: String) -> Bool { state.buffers[path]?.canRedoTyping ?? false }

    /// Undoes the last typing in this file: what isn't committed yet, else its last committed typing, as a step.
    public func undoTyping(in path: String) {
        guard let buffer = state.buffers[path] else { return }
        if buffer.hasUncommittedText {
            state.buffers[path]?.text = buffer.committed
            if !hasUncommittedText { pendingCommit?.cancel() }
            return
        }
        guard let previous = buffer.past.last else { return }
        commitTyping()
        setCommitted(previous, of: path, typing: .undo)
    }

    public func redoTyping(in path: String) {
        guard let buffer = state.buffers[path], !buffer.hasUncommittedText, let next = buffer.future.last else { return }
        commitTyping()
        setCommitted(next, of: path, typing: .redo)
    }

    private enum TypingStep { case commit, undo, redo }

    private func setCommitted(_ text: String, of path: String, typing step: TypingStep) {
        guard var buffer = state.buffers[path] else { return }
        var next = state
        do throws(EPUBError) {
            try next.document.replaceContents(of: path, with: buffer.bytes(for: text))
        } catch {
            // The file can't take new bytes: nothing is committed, and the text goes back to what the book holds.
            state.buffers[path]?.text = buffer.committed
            return
        }
        switch step {
        case .commit:
            buffer.past.append(buffer.committed)
            buffer.future.removeAll()
        case .undo:
            buffer.past.removeLast()
            buffer.future.append(buffer.committed)
        case .redo:
            buffer.future.removeLast()
            buffer.past.append(buffer.committed)
        }
        buffer.committed = text
        buffer.text = text
        next.buffers[path] = buffer
        next.content = newContent()
        if path == next.document.packagePath, next.document.metadata != state.document.metadata || next.refusal != nil {
            next.form = MetadataFormValues(next.document.metadata)
            next.refusal = nil
        }
        push(next)
        typingField = nil
    }

    // MARK: Saving and other versions

    /// What a save writes, with typing committed first; nil while EPUBCore refuses the form's metadata. `saved(_:as:)`
    /// takes the same value back once it is saved.
    public func versionToSave() -> SavedVersion? {
        commitTyping()
        guard state.refusal == nil else { return nil }
        return SavedVersion(document: state.document, content: state.content)
    }

    public struct SavedVersion: Sendable {
        public let document: EPUBDocument
        let content: Int
    }

    /// Records that `version` was saved as `file`. Edits made since stay unsaved, and undo goes on reaching back past it.
    public func saved(_ version: SavedVersion, as file: FileRef) {
        base = file
        savedMetadata = Self.asSaved(version.document.metadata, in: version.document)
        savedContent = version.content
    }

    // MARK: Internals

    private func push(_ next: State, replacingLast: Bool = false) {
        if !replacingLast { past.append(state.committed) }
        future.removeAll()
        state = next
    }

    private func newContent() -> Int {
        defer { nextContent += 1 }
        return nextContent
    }

    private func isEditable(_ path: String) -> Bool {
        path == state.document.packagePath
            || (state.document.manifest.contains { $0.path == path } && path != "mimetype" && !path.hasPrefix("META-INF/"))
    }

    /// Reopens each open file among `paths` whose bytes in `next` differ from its text, which clears its typing undo,
    /// and closes those `next` no longer has.
    private func reloadChangedBuffers(in next: inout State, paths: [String]) {
        for path in paths {
            guard let buffer = next.buffers[path] else { continue }
            guard let bytes = try? next.document.contents(of: path) else {
                next.buffers[path] = nil
                continue
            }
            if bytes != buffer.bytes(for: buffer.committed) {
                next.buffers[path] = TextBuffer(path: path, bytes: bytes, editable: isEditable(path))
            }
        }
    }

    /// `metadata` as the book reads it back once saved with it.
    private static func asSaved(_ metadata: BookMetadata, in document: EPUBDocument) -> BookMetadata {
        var document = document
        return (try? document.replaceMetadata(with: metadata.forSaving)).map { _ in document.metadata } ?? metadata
    }
}
