import ContentEditor
import EPUBCore
import SwiftUI
import WebKit

/// A book Work's files, on iPad: the file browser beside the open file, or in a narrow window the browser alone, from
/// which a file opens on a page of its own. Edits share the details form's session: one Save, one undo.
struct BookContentView: View {
    let editor: BookEditor
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The open file's path. A file opened in the browser-alone layout stays open as the window widens.
    @State private var selection: String?
    /// In the browser-alone layout, the file open on its own page. A layout change to it opens none: a larger text size
    /// switches to it, and a page pushed as the text grows would be a surprise.
    @State private var pushed: String?

    var body: some View {
        Group {
            switch editor.state {
            case .opening:
                ProgressView()
            case .unavailable(let problem):
                ContentUnavailableView {
                    Label("This Work Can’t Be Opened", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: problem.explanation)
                }
            case .editing:
                files
            }
        }
        .notices(of: editor, goToLanding: openLanding)
        // Asked for on the details, before this page was pushed.
        .onAppear(perform: openLanding)
        .navigationTitle("Content")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditorToolbar(editor: editor) }
        // The open file stays open under a new name, as after a rename or its undo; one an undo or a delete took away
        // closes.
        .onChange(of: editor.files) { old, new in
            selection = Self.openPath(selection, from: old, to: new)
            pushed = Self.openPath(pushed, from: old, to: new)
        }
    }

    /// Opens the file the editor's `landing` names; its text then goes to the line.
    private func openLanding() {
        guard let path = editor.openLanding() else { return }
        selection = path
        if browsesAlone { pushed = path }
    }

    private var browsesAlone: Bool { BrowsesAlone.when(sizeClass, dynamicTypeSize) }

    /// The layouts: the browser beside the open file, or at the accessibility text sizes and in a narrow window, where
    /// a file's name needs the whole width, the browser alone.
    private var files: some View {
        layout
            // Outside the layouts, so the page goes when the layout that pushed it does (QA #65).
            .navigationDestination(item: $pushed) { path in
                FileDetail(editor: editor, path: path)
                    // Its own: the browser's are beneath it, where they don't show.
                    .notices(of: editor, goToLanding: openLanding)
                    // The page watches for the side-by-side layout itself: the page beneath sees no change (QA #65).
                    .modifier(BrowsesAlone { pushed = nil })
                    .toolbar {
                        ToolbarItem(placement: .principal) {
                            if let file = editor.files.file(path) {
                                Text(verbatim: file.name).font(.headline)
                                    .accessibilityLabel(Text(verbatim: file.spokenName))
                                    .accessibilityAddTraits(.isHeader)
                            }
                        }
                        EditorToolbar(editor: editor)
                    }
            }
    }

    @ViewBuilder private var layout: some View {
        if browsesAlone {
            FileBrowser(editor: editor, selection: Binding { pushed } set: { pushed = $0; if let path = $0 { selection = path } })
        } else {
            HStack(spacing: 0) {
                FileBrowser(editor: editor, selection: $selection)
                    .frame(width: 340)
                Divider()
                FileDetail(editor: editor, path: selection)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// Where the file open at `path` is once the files are `new`: the same path, or for a reading-order file the same
    /// item, or the file that took its place in the reading order, as a renamed file does whose item is named after it.
    /// Nil once it is gone.
    static func openPath(_ path: String?, from old: BookFiles, to new: BookFiles) -> String? {
        guard let path else { return nil }
        if new.contains(path) { return path }
        guard let item = old.file(path)?.spineItem else { return nil }
        if let same = new.file(for: item) { return same.path }
        let (before, after) = (old.files(in: .readingOrder), new.files(in: .readingOrder))
        guard before.count == after.count, let index = before.firstIndex(where: { $0.path == path }),
              !old.contains(after[index].path) else { return nil }
        return after[index].path
    }
}

/// Undo, Redo and Save, for every page of a Work that edits it.
struct EditorToolbar: ToolbarContent {
    let editor: BookEditor
    /// Runs before a save, as to end typing in a field.
    var beforeSaving: () -> Void = {}

    var body: some ToolbarContent {
        if editor.state == .editing {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Undo", systemImage: "arrow.uturn.backward") { editor.undo() }
                    .disabled(!editor.canUndo)
                    .keyboardShortcut("z")
                    .accessibilityIdentifier("undoEdit")
                Button("Redo", systemImage: "arrow.uturn.forward") { editor.redo() }
                    .disabled(!editor.canRedo)
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .accessibilityIdentifier("redoEdit")
            }
            ToolbarItem(placement: .confirmationAction) {
                if editor.isSaving {
                    ProgressView()
                } else {
                    Button("Save") {
                        beforeSaving()
                        Task { await editor.save() }
                    }
                    .disabled(!editor.canSave)
                    .keyboardShortcut("s")
                    .accessibilityIdentifier("saveMetadata")
                }
            }
        }
    }
}

@MainActor enum Device {
    /// A Work's files can be edited here: on iPad, whose screen has room for them, and not on iPhone.
    static var editsContent: Bool { UIDevice.current.userInterfaceIdiom == .pad }
}

/// The book's files in sections. Reading-order files can be added, renamed, moved and deleted, from each file's
/// context menu, by dragging, and with VoiceOver's actions.
private struct FileBrowser: View {
    let editor: BookEditor
    @Binding var selection: String?
    @State private var renaming: BookFiles.File?
    @State private var newName = ""
    @State private var deleting: Deletion?

    private struct Deletion {
        let file: BookFiles.File
        let brokenLinks: Int
    }

    var body: some View {
        let files = editor.files
        List {
            if let problem = files.packageProblem {
                Section {
                    ProblemLabel(text: Text("The package document has a mistake on line \(problem.line.asLineNumber). Files can’t be added, renamed, moved or deleted until it’s fixed."))
                        .accessibilityIdentifier("packageProblem")
                }
            }
            ForEach(files.groups, id: \.section) { group in
                Section {
                    if group.section == .readingOrder {
                        ForEach(group.files) { file in row(file, in: group.files) }
                            .onMove { from, to in move(from, to, in: group.files) }
                    } else {
                        ForEach(group.files) { file in row(file, in: group.files) }
                    }
                } header: {
                    // In the primary color: the system's grey is too faint on the grouped background.
                    Text(group.section.name).font(.headline).foregroundStyle(Color.primary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom) {
            Button { addFile(after: addingAfter(files)) } label: {
                // Text in the primary color: white on the tint is too faint.
                Label("Add File", systemImage: "doc.badge.plus").foregroundStyle(Color.primary)
            }
                .buttonStyle(.bordered)
                .disabled(addingAfter(files) == nil || editor.isSaving)
                .accessibilityIdentifier("addFile")
                .padding(8)
                .frame(maxWidth: .infinity)
                // Opaque, so no section's text shows through as it scrolls under.
                .background(Color(uiColor: .systemGroupedBackground))
        }
        .alert("Rename File", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }, presenting: renaming) { file in
            TextField("Name", text: $newName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("fileNameField")
            Button("Cancel", role: .cancel) {}
            Button("Rename") {
                _ = editor.renameFile(file, to: newName)
            }
        } message: { file in
            if file.fileExtension.isEmpty {
                Text("Links to it in other files are updated.")
            } else {
                Text("It keeps its extension, \(file.fileExtension). Links to it in other files are updated.")
            }
        }
        .confirmationDialog(Text("Delete “\(deleting?.file.name ?? "")”?"), isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
                            titleVisibility: .visible, presenting: deleting) { deletion in
            Button("Delete", role: .destructive) { editor.deleteFile(deletion.file) }
            Button("Cancel", role: .cancel) {}
        } message: { deletion in
            if deletion.brokenLinks == 0 {
                Text("No links in other files point to it. Its table of contents entries are removed.")
            } else {
                Text("^[\(deletion.brokenLinks) link](inflect: true) in other files will point to nothing. Its table of contents entries are removed.")
            }
        }
    }

    /// The file Add puts a new one after: the open reading-order file, or else the last.
    private func addingAfter(_ files: BookFiles) -> BookFiles.File? {
        let order = files.files(in: .readingOrder)
        return order.first { $0.path == selection } ?? order.last
    }

    private func row(_ file: BookFiles.File, in siblings: [BookFiles.File]) -> some View {
        HStack(spacing: 4) {
            Button { selection = file.path } label: {
                FileRow(file: file, unsaved: editor.fileHasUnsavedChanges(file.path), selected: selection == file.path)
            }
            .buttonStyle(.plain)
            .accessibilityActions { actions(file, in: siblings) }
            if file.spineItem != nil {
                // Beside the drag that a long press starts, a menu anyone can find.
                Menu {
                    actions(file, in: siblings)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .imageScale(.large)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Actions for “\(file.name)”"))
                .accessibilityIdentifier("fileActions-\(file.name)")
            }
        }
        // A light fill marks the open file: white text on the tint, as List's selection draws it, is too faint.
        .listRowBackground(selection == file.path ? Color(uiColor: .systemGray4) : Color(uiColor: .secondarySystemGroupedBackground))
        .contextMenu { actions(file, in: siblings) }
    }

    @ViewBuilder private func actions(_ file: BookFiles.File, in siblings: [BookFiles.File]) -> some View {
        if file.spineItem != nil, let index = siblings.firstIndex(of: file) {
            Button("Add File After", systemImage: "doc.badge.plus") { addFile(after: file) }
            Button("Rename", systemImage: "pencil") {
                newName = file.nameWithoutExtension
                renaming = file
            }
            if index > 0 {
                Button("Move Up", systemImage: "arrow.up") { editor.moveFile(file, to: index - 1) }
            }
            if index < siblings.count - 1 {
                Button("Move Down", systemImage: "arrow.down") { editor.moveFile(file, to: index + 1) }
            }
            Button("Delete", systemImage: "trash", role: .destructive) {
                if let count = editor.linksBrokenByDeleting(file) { deleting = Deletion(file: file, brokenLinks: count) }
            }
        }
    }

    private func addFile(after file: BookFiles.File?) {
        guard let file, let added = editor.addFile(after: file) else { return }
        selection = added.path
    }

    private func move(_ from: IndexSet, _ to: Int, in files: [BookFiles.File]) {
        guard let index = from.first else { return }
        // `to` counts the moving file where it was; the book counts positions without it.
        editor.moveFile(files[index], to: to > index ? to - 1 : to)
    }
}

private struct FileRow: View {
    let file: BookFiles.File
    let unsaved: Bool
    let selected: Bool

    var body: some View {
        HStack(spacing: 8) {
            Label { Text(verbatim: file.name) } icon: { Image(systemName: file.symbol) }
                .frame(maxWidth: .infinity, alignment: .leading)
            if unsaved {
                Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: file.spokenName))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityValue(unsaved ? Text("Unsaved changes") : Text(verbatim: ""))
        .accessibilityIdentifier("file-\(file.name)")
    }
}

/// The open file: its text to edit, its picture, or why it doesn't open.
private struct FileDetail: View {
    let editor: BookEditor
    let path: String?

    var body: some View {
        if let path, let file = editor.files.file(path) {
            switch file.opening {
            // Its own view per file: the cursor's line, and the switch, start again with each.
            case .text: TextFile(editor: editor, path: path).id(path)
            case .picture: PictureFile(editor: editor, file: file)
            case .none:
                ContentUnavailableView("This File Doesn’t Open Here", systemImage: "doc",
                                       description: Text("Tsuzuri opens markup, styles and pictures."))
            }
        } else {
            ContentUnavailableView("No File Open", systemImage: "doc.text", description: Text("Choose a file to open it."))
        }
    }
}

/// A file's text, edited in plain text until the code editor comes, with the live preview of its page beside it, or a
/// switch away from it where there's no room.
private struct TextFile: View {
    let editor: BookEditor
    let path: String
    @State private var cursorLine = 1
    @State private var showsPreview = false
    /// The first markup problem, found once typing pauses: what Save would refuse.
    @State private var problem: SaveProblem?
    /// The file `problem` was found in.
    @State private var checked: String?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if let buffer = editor.openedText(path) {
                Group {
                    if let reason = buffer.readOnlyReason {
                        ContentUnavailableView("This File Can’t Be Edited", systemImage: "lock.doc",
                                               description: Text(reason == .notText ? "Its text isn’t in an encoding Tsuzuri reads." : "This part of the EPUB can’t be changed."))
                    } else if let preview = editor.preview, editor.files.file(path)?.hasPreview == true {
                        withPreview(preview, text: buffer.text)
                    } else {
                        text
                    }
                }
                // Marked again once typing pauses; at once for a file just opened.
                .task(id: Refresh(path: path, text: buffer.text)) {
                    if checked == path { try? await Task.sleep(for: BookEditingSession.typingPause) }
                    guard !Task.isCancelled else { return }
                    problem = editor.markupProblem(in: path)
                    checked = path
                }
            } else if editor.contents(of: path) == nil {
                // Listed by the package, which can name a file the EPUB lacks.
                ContentUnavailableView("This File Is Missing", systemImage: "questionmark.folder",
                                       description: Text("The package document lists it, but it isn’t in the EPUB."))
                    .accessibilityIdentifier("fileMissing")
            } else {
                ProgressView()
            }
        }
        // Opened here, not as the view draws: opening a file changes the session. An undo of a step from before the file
        // was opened closes it, as does a reload, so then it opens again.
        .onChange(of: editor.openedText(path) == nil, initial: true) { _, isClosed in
            if isClosed { editor.openText(path) }
        }
        // A line to go to is in the text, not the preview.
        .onChange(of: landingLine, initial: true) { if landingLine != nil { showsPreview = false } }
    }

    /// The line of this file to go to.
    private var landingLine: Int? { editor.landing.flatMap { $0.path == path ? $0.line : nil } }

    private var text: some View {
        CodeEditor(text: Binding { editor.openedText(path)?.text ?? "" } set: { editor.type($0, in: path) },
                   language: editor.files.file(path).flatMap { CodeLanguage(mediaType: $0.mediaType) },
                   label: String(localized: "File Text"),
                   isEditable: !editor.isSaving, markedLine: checked == path ? problem?.line : nil,
                   goTo: landingLine, wentTo: { editor.landed() },
                   undo: { editor.undo() }, redo: { editor.redo() }, canUndo: editor.canUndo, canRedo: editor.canRedo,
                   isStep: editor.isStep) {
            cursorLine = $0
        }
            .overlay(alignment: .bottom) {
                if let problem, checked == path {
                    Text("Mistake on line \(problem.line.asLineNumber)")
                        .modifier(Note())
                        .accessibilityIdentifier("markupProblem")
                }
            }
    }

    @ViewBuilder private func withPreview(_ preview: BookPreview, text typed: String) -> some View {
        Group {
            if sizeClass == .regular && !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 0) {
                    text
                    Divider()
                    PreviewPane(preview: preview, path: path)
                }
            } else {
                VStack(spacing: 0) {
                    Picker("Show", selection: $showsPreview) {
                        Text("Text").tag(false)
                        Text("Preview").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .padding(8)
                    .accessibilityIdentifier("previewSwitch")
                    if showsPreview { PreviewPane(preview: preview, path: path) } else { text }
                }
            }
        }
        // Shown again once typing pauses, as the session commits it; at once for a file just opened.
        .task(id: Refresh(path: path, text: typed)) {
            if preview.page != nil { try? await Task.sleep(for: BookEditingSession.typingPause) }
            guard !Task.isCancelled else { return }
            preview.show(path)
            await preview.refresh()
        }
        .task(id: cursorLine) { await preview.scroll(toLine: cursorLine) }
    }

    private struct Refresh: Equatable {
        let path: String
        let text: String
    }
}

/// The live preview of the file open at `path`, with word of a pause while the markup is broken, naming the file when
/// it isn't the one open; and, for a stylesheet no page shown uses, word of why its edits don't show.
private struct PreviewPane: View {
    let preview: BookPreview
    let path: String

    var body: some View {
        if preview.stylesheetIsUnused, preview.page == nil {
            ContentUnavailableView("No Preview", systemImage: "paintbrush", description: Text(Self.unused))
                .accessibilityIdentifier("filePreview")
        } else {
            webView
        }
    }

    private static let unused: LocalizedStringKey = "No file in the reading order uses this stylesheet."

    private var webView: some View {
        PreviewWebView(webView: preview.webView)
            .accessibilityLabel(Text("Preview"))
            .accessibilityIdentifier("filePreview")
            .overlay(alignment: .top) {
                if let pause = preview.pause {
                    Group {
                        if pause.page == path {
                            Text("Preview paused: line \(pause.line.asLineNumber)")
                        } else {
                            Text("Preview paused: \((pause.page as NSString).lastPathComponent), line \(pause.line.asLineNumber)")
                        }
                    }
                    .modifier(Note())
                    .accessibilityIdentifier("previewPaused")
                } else if preview.stylesheetIsUnused {
                    Text(Self.unused)
                        .modifier(Note())
                        .accessibilityIdentifier("previewUnused")
                }
            }
    }

}

/// Shows the preview's one web view; layouts that switch hand it from one place to the next.
private struct PreviewWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> UIView { UIView() }

    func updateUIView(_ container: UIView, context: Context) {
        guard webView.superview !== container else { return }
        webView.removeFromSuperview()
        webView.frame = container.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(webView)
    }

    static func dismantleUIView(_ container: UIView, coordinator: ()) {
        container.subviews.forEach { $0.removeFromSuperview() }
    }
}

/// A word laid over the editor or the preview.
private struct Note: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.callout)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .padding(8)
    }
}

/// A picture in the book, which can't be changed.
private struct PictureFile: View {
    let editor: BookEditor
    let file: BookFiles.File
    @State private var picture: UIImage?
    /// An SVG's bytes, which UIImage doesn't draw: SVG is common for covers in EPUB 3.
    @State private var vector: Data?
    @State private var loaded = false

    var body: some View {
        Group {
            if let vector {
                VectorPicture(svg: vector, mediaType: file.mediaType)
                    .padding()
                    .accessibilityElement()
                    .accessibilityLabel(Text(verbatim: file.name))
                    .accessibilityAddTraits(.isImage)
                    .accessibilityIdentifier("filePicture")
            } else if let picture {
                Image(uiImage: picture).resizable().scaledToFit().padding()
                    .accessibilityLabel(Text(verbatim: file.name))
                    .accessibilityIdentifier("filePicture")
            } else if loaded {
                ContentUnavailableView("This Picture Can’t Be Shown", systemImage: "photo",
                                       description: Text("Tsuzuri can’t draw pictures of this kind."))
            } else {
                ProgressView()
            }
        }
        .task(id: file.path) {
            (loaded, picture, vector) = (false, nil, nil)
            let data = editor.contents(of: file.path)
            if file.isVector {
                vector = data
            } else {
                picture = await Task.detached { data.flatMap { UIImage(data: $0)?.preparingForDisplay() } }.value
            }
            loaded = true
        }
    }
}

/// An SVG picture, drawn by WebKit on a `VectorPicturePage`.
private struct VectorPicture: UIViewRepresentable {
    let svg: Data
    let mediaType: String

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        guard context.coordinator.shown != svg else { return }
        context.coordinator.shown = svg
        view.loadHTMLString(VectorPicturePage.html(svg, mediaType: mediaType), baseURL: nil)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator { var shown: Data? }
}

extension BookFiles.File {
    var fileExtension: String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[dot...])
    }

    var nameWithoutExtension: String { String(name.dropLast(fileExtension.count)) }

    /// The name as VoiceOver reads it: its extension spoken as a word, not as part of a name.
    var spokenName: String {
        fileExtension.isEmpty ? name : "\(nameWithoutExtension), \(fileExtension.dropFirst().uppercased())"
    }

    var symbol: String {
        if spineItem != nil { return "doc.text" }
        switch BookFiles.section(ofMediaType: mediaType) {
        case .styles: return "paintbrush"
        case .images: return "photo"
        case .fonts: return "textformat"
        case .readingOrder, .other: return "doc"
        }
    }
}

extension BookFiles.Section {
    var name: LocalizedStringKey {
        switch self {
        case .readingOrder: "Reading Order"
        case .styles: "Styles"
        case .images: "Pictures"
        case .fonts: "Fonts"
        case .other: "Other"
        }
    }
}

/// Whether the files are browsed alone, at the accessibility text sizes and in a narrow window, where a file's name
/// needs the whole width. On a page shown only then, `leave` runs once the window has room for both again.
private struct BrowsesAlone: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let leave: () -> Void

    static func when(_ sizeClass: UserInterfaceSizeClass?, _ size: DynamicTypeSize) -> Bool {
        sizeClass == .compact || size.isAccessibilitySize
    }

    func body(content: Content) -> some View {
        content.onChange(of: Self.when(sizeClass, dynamicTypeSize)) { _, alone in if !alone { leave() } }
    }
}
