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
    struct State: Sendable {
        var document: EPUBDocument
        var form: MetadataFormValues
        /// Why the document doesn't hold the form's metadata: EPUBCore refused it.
        var refusal: EPUBError?
        /// Open files, by path.
        var buffers: [String: TextBuffer] = [:]
        /// The file operation the document holds last.
        var operation = OperationStamp.none
        /// The files typing changed since the session began.
        var typedIn: Set<String> = []
        /// The document's metadata as the book reads it back once saved.
        var metadataAsSaved: BookMetadata

        /// The form shows the metadata the package now holds, as after an edit to its bytes.
        mutating func showDocumentMetadata() {
            form = MetadataFormValues(document.metadata)
            refusal = nil
            metadataAsSaved = BookEditingSession.asSaved(document.metadata, in: document)
        }

        /// Without typing not yet committed, which belongs to no step.
        var committed: State {
            var state = self
            for path in buffers.keys {
                state.buffers[path]?.text = buffers[path]!.committed
                state.buffers[path]?.refusal = nil
            }
            return state
        }
    }

    private var state: State
    private var past: [State] = []
    private var future: [State] = []
    /// The metadata field being typed in: what is typed there until `endTyping` is one step.
    private var typingField: MetadataField?
    /// Files with typing not yet committed, the one typed in last at the end: committed in that order.
    private var typingOrder: [String] = []
    private var nextOperation = OperationStamp.none

    /// The file the book was opened from, or last saved as.
    public private(set) var base: FileRef
    /// The book as last saved.
    private var saved: State
    /// The metadata as last saved, as the book reads it back.
    public var savedMetadata: BookMetadata { saved.metadataAsSaved }
    /// The committed book differs from the saved one in something a save would write. Worked out when either changes,
    /// not on every keystroke.
    private var differsFromSaved = false

    /// How long typing waits after the last keystroke before it becomes a step.
    public static let typingPause = Duration.milliseconds(300)
    /// Runs an action once a duration has passed, returning what cancels it.
    public typealias Schedule = @MainActor (Duration, @escaping @MainActor () -> Void) -> Cancel
    public typealias Cancel = @MainActor () -> Void
    private let schedule: Schedule
    /// Cancels the commit that waits for typing to pause.
    private var cancelPendingCommit: Cancel?
    /// The directory of the EPUB the document reads unchanged files from, which the session removes when it ends.
    private let directory: URL?

    /// Edits `document`, opened from `base`. When `owning` is given, the session removes that directory when it ends:
    /// every step's document reads from the file there, so it has to outlast the steps, also across a save.
    public init(document: EPUBDocument, base: FileRef, owning directory: URL? = nil,
                schedule: @escaping Schedule = BookEditingSession.afterDelay) {
        let opened = State(document: document, form: MetadataFormValues(document.metadata),
                           metadataAsSaved: Self.asSaved(document.metadata, in: document))
        state = opened
        saved = opened
        self.base = base
        self.directory = directory
        self.schedule = schedule
    }

    deinit {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    // MARK: The book

    /// The working copy, with every committed step.
    public var document: EPUBDocument { state.document }
    public var form: MetadataFormValues { state.form }
    public var metadata: BookMetadata { state.form.metadata }
    /// Why the book won't take the form's metadata, or typing in a file.
    /// With more than one file refused, the one typed in first.
    public var refusal: EPUBError? { state.refusal ?? typingOrder.lazy.compactMap { self.state.buffers[$0]?.refusal }.first }

    public var canUndo: Bool { !past.isEmpty || hasUncommittedText }
    public var canRedo: Bool { !future.isEmpty && !hasUncommittedText }

    /// The book is as an undo or redo left it, not as a change made since.
    public private(set) var isFromUndoOrRedo = false

    /// The book differs from the saved EPUB in something a save would write, or holds typing not yet committed.
    public var hasUnsavedChanges: Bool {
        state.refusal != nil || state.form.isSeriesNumberInvalid || hasUncommittedText || differsFromSaved
    }

    public func undo() {
        commitTyping()
        guard let previous = past.popLast() else { return }
        let current = state
        future.append(current.committed)
        state = previous
        isFromUndoOrRedo = true
        keepOpenFiles(from: current)
        keepRefusedTyping(from: current)
        typingField = nil
        compareWithSaved()
    }

    public func redo() {
        commitTyping()
        guard let next = future.popLast() else { return }
        let current = state
        past.append(current.committed)
        state = next
        isFromUndoOrRedo = true
        keepOpenFiles(from: current)
        keepRefusedTyping(from: current)
        typingField = nil
        compareWithSaved()
    }

    /// A file opened since the step was made stays open, unless the book no longer has it.
    private func keepOpenFiles(from old: State) {
        for path in old.buffers.keys { _ = buffer(path) }
    }

    /// Typing the book refused belongs to no step, so it stays shown across one, and is tried on the book as it is then.
    private func keepRefusedTyping(from old: State) {
        for path in typingOrder {
            guard let buffer = old.buffers[path], buffer.refusal != nil, state.buffers[path] != nil else { continue }
            state.buffers[path]?.text = buffer.text
            state.buffers[path]?.refusal = buffer.refusal
        }
        recheckRefusedTyping()
    }

    /// Tries typing the book refused on the book as it now is: when the book would take it, the refusal goes and the
    /// typing commits after the usual pause.
    private func recheckRefusedTyping() {
        var taken = false
        for path in typingOrder {
            guard let buffer = state.buffers[path], buffer.refusal != nil, buffer.hasUncommittedText else { continue }
            var probe = state.document
            do throws(EPUBError) {
                try probe.replaceContents(of: path, with: buffer.bytes(for: buffer.text))
                state.buffers[path]?.refusal = nil
                taken = true
            } catch {
                state.buffers[path]?.refusal = error
            }
        }
        if taken { scheduleCommit() }
    }

    private func scheduleCommit() {
        cancelPendingCommit?()
        // Weak, so a pause under way doesn't keep a closed book's session, and its files, alive.
        cancelPendingCommit = schedule(Self.typingPause) { [weak self] in self?.commitTyping() }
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
            next.metadataAsSaved = next.document.metadata
        } catch {
            next.refusal = error
        }
        reloadChangedBuffers(in: &next, paths: [next.document.packagePath])
        let continuesTyping = field != nil && field == typingField && !past.isEmpty
        push(next, replacingLast: continuesTyping)
        typingField = field
    }

    public func endTyping() { typingField = nil }

    /// A metadata field is being typed in, until `endTyping` or another step.
    public var isTypingInAField: Bool { typingField != nil }

    // MARK: File operations

    /// Makes one undoable change to the book's files, such as moving, adding, renaming or deleting a file in the
    /// reading order. Open files it rewrites show the new text and lose their typing undo; open files it removes close.
    @discardableResult
    public func change<T, E: Error>(_ operation: (inout EPUBDocument) throws(E) -> T) throws(E) -> T {
        commitTyping()
        var next = state
        let result = try operation(&next.document)
        if next.document.metadata != state.document.metadata { next.showDocumentMetadata() }
        next.operation = newOperation()
        reloadChangedBuffers(in: &next, paths: Array(next.buffers.keys))
        push(next)
        recheckRefusedTyping()
        typingField = nil
        return result
    }

    /// The links in other files that deleting `item` would leave pointing at nothing, with typing committed first so
    /// they are counted in the text as shown. Nothing is deleted. Throws what the delete would.
    public func linksBrokenByDeleting(_ item: SpineItem) throws(EPUBError) -> [BrokenLink] {
        commitTyping()
        var probe = state.document
        return try probe.deleteSpineItem(item)
    }

    /// The file at `path` has typing not yet committed, or differs from the saved book, as a file added or renamed since
    /// it was saved does.
    public func fileHasUnsavedChanges(_ path: String) -> Bool {
        state.buffers[path]?.hasUncommittedText == true || !state.document.contentsMatch(of: path, in: saved.document)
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

    /// The file at `path` is open for editing, so `buffer` returns it without opening it.
    public func isOpen(_ path: String) -> Bool { state.buffers[path] != nil }

    /// The files open for editing.
    public var openPaths: [String] { Array(state.buffers.keys) }

    /// Shows `text` as the file's, and commits it as a step once typing has paused for `typingPause`.
    public func type(_ text: String, in path: String) {
        guard let buffer = buffer(path), !buffer.isReadOnly else { return }
        state.buffers[path]?.text = text
        state.buffers[path]?.refusal = nil
        typingOrder.removeAll { $0 == path }
        typingOrder.append(path)
        scheduleCommit()
    }

    /// Typing shown in any file but not yet a step.
    public var hasUncommittedText: Bool { state.buffers.values.contains(where: \.hasUncommittedText) }

    /// The first problem in the markup of the open file at `path`, with typing not yet committed, as Save would report it
    /// once the file is changed. A file the book arrived with broken is marked from the start, though Save takes it
    /// until it is changed. Nil when there is none, and for a file that isn't open, is read-only, or isn't one Save checks.
    public func markupProblem(in path: String) -> SaveProblem? {
        guard let buffer = state.buffers[path], !buffer.isReadOnly else { return nil }
        return state.document.markupProblem(in: buffer.bytes, at: path)
    }

    /// Makes typing not yet committed a step now. Every other step, and saving, does this first. Typing the book
    /// refuses stays to be tried again, here once another file's typing changed the book, and at each later commit.
    public func commitTyping() {
        cancelPendingCommit?()
        cancelPendingCommit = nil
        var committed = true
        while committed, !typingOrder.isEmpty {
            committed = false
            let order = typingOrder
            typingOrder.removeAll()
            for path in order {
                guard let buffer = state.buffers[path], buffer.hasUncommittedText else { continue }
                if case .success = setCommitted(buffer.text, of: path, typing: .commit) { committed = true }
            }
        }
    }

    public func canUndoTyping(in path: String) -> Bool { state.buffers[path]?.canUndoTyping ?? false }
    public func canRedoTyping(in path: String) -> Bool { state.buffers[path]?.canRedoTyping ?? false }

    /// Undoes the last typing in this file: what isn't committed yet, else its last committed typing, as a step. Returns
    /// why the book refused it, when it did: nothing then changes, and the caller shows the reason.
    public func undoTyping(in path: String) -> EPUBError? {
        guard let buffer = state.buffers[path] else { return nil }
        if buffer.hasUncommittedText {
            state.buffers[path]?.text = buffer.committed
            state.buffers[path]?.refusal = nil
            typingOrder.removeAll { $0 == path }
            if !hasUncommittedText {
                cancelPendingCommit?()
                cancelPendingCommit = nil
            }
            return nil
        }
        guard let previous = buffer.past.last else { return nil }
        commitTyping()
        return typingStep(previous, of: path, .undo)
    }

    /// Returns why the book refused it, when it did: nothing then changes, and the caller shows the reason.
    public func redoTyping(in path: String) -> EPUBError? {
        guard let buffer = state.buffers[path], !buffer.hasUncommittedText, let next = buffer.future.last else { return nil }
        commitTyping()
        return typingStep(next, of: path, .redo)
    }

    /// A typing undo or redo, after which typing the book refused before may be taken.
    private func typingStep(_ text: String, of path: String, _ step: TypingStep) -> EPUBError? {
        switch setCommitted(text, of: path, typing: step) {
        case .success:
            commitTyping()
            return nil
        case .failure(let error):
            return error
        }
    }

    private enum TypingStep { case commit, undo, redo }

    /// Whether the book took the text. A refused commit stays shown with its reason, to be tried again; a refused undo or
    /// redo leaves the file as it was.
    @discardableResult
    private func setCommitted(_ text: String, of path: String, typing step: TypingStep) -> Result<Void, EPUBError> {
        guard var buffer = state.buffers[path] else { return .success(()) }
        var next = state
        do throws(EPUBError) {
            try next.document.replaceContents(of: path, with: buffer.bytes(for: text))
        } catch {
            // The file can't take these bytes. Typing stays shown and uncommitted, which blocks a save, says why, and is
            // tried again at the next commit.
            guard step == .commit else { return .failure(error) }
            state.buffers[path]?.refusal = error
            if !typingOrder.contains(path) { typingOrder.append(path) }
            return .failure(error)
        }
        buffer.refusal = nil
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
        next.typedIn.insert(path)
        if path == next.document.packagePath, next.document.metadata != state.document.metadata || next.refusal != nil {
            next.showDocumentMetadata()
        }
        push(next)
        typingField = nil
        return .success(())
    }

    // MARK: Saving and other versions

    /// What a save writes, with typing committed first; nil while EPUBCore refuses the form's metadata or typing. `saved(_:as:)`
    /// takes the same value back once it is saved.
    public func versionToSave() -> SavedVersion? {
        commitTyping()
        guard refusal == nil else { return nil }
        return SavedVersion(state: state.committed)
    }

    public struct SavedVersion: Sendable {
        let state: State
        public var document: EPUBDocument { state.document }
    }

    /// Records that `version` was saved as `file`. Edits made since stay unsaved, and undo goes on reaching back past it.
    public func saved(_ version: SavedVersion, as file: FileRef) {
        base = file
        saved = version.state
        compareWithSaved()
    }

    // MARK: Internals

    /// The real clock: `action` runs on the main queue once `delay` has passed. On Dispatch, not in a task: awaiting a
    /// sleep in a task here crashed Swift 6.3's debug builds ("freed pointer was not the last allocation").
    public static func afterDelay(_ delay: Duration, _ action: @escaping @MainActor () -> Void) -> Cancel {
        let item = DispatchWorkItem { MainActor.assumeIsolated { action() } }
        let seconds = Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
        return { item.cancel() }
    }

    private func push(_ next: State, replacingLast: Bool = false) {
        if !replacingLast { past.append(state.committed) }
        future.removeAll()
        state = next
        isFromUndoOrRedo = false
        compareWithSaved()
    }

    private func compareWithSaved() { differsFromSaved = Self.differs(state, from: saved) }

    private func newOperation() -> OperationStamp {
        nextOperation = nextOperation.next
        return nextOperation
    }

    /// Tells file operations apart: each gets a new one, and undo brings back the one the document held.
    struct OperationStamp: Equatable, Sendable {
        private let value: Int
        static let none = OperationStamp(value: 0)
        var next: OperationStamp { OperationStamp(value: value + 1) }
    }

    /// Whether a save of `state` would write other than `saved` holds: another file operation, other metadata, or other
    /// bytes in a file typing changed in either.
    private static func differs(_ state: State, from saved: State) -> Bool {
        guard state.operation == saved.operation, state.metadataAsSaved == saved.metadataAsSaved else { return true }
        return state.typedIn.union(saved.typedIn).contains { path in
            (try? state.document.contents(of: path)) != (try? saved.document.contents(of: path))
        }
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
    fileprivate nonisolated static func asSaved(_ metadata: BookMetadata, in document: EPUBDocument) -> BookMetadata {
        var document = document
        return (try? document.replaceMetadata(with: metadata.forSaving)).map { _ in document.metadata } ?? metadata
    }
}
