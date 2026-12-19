import BookLookup
import ComicStructure
import Persistence
import SwiftUI
import UniformTypeIdentifiers

enum LibraryStyle: String { case grid, list }

struct LibraryView: View {
    let model: LibraryModel
    let lookup: BookLookup
    /// What Import EPUBs imports instead of showing the Files picker: a UI test's fixtures (Debug builds only).
    var fixtureEPUBs: [URL]?

    @AppStorage("libraryStyle") private var style = LibraryStyle.grid
    @AppStorage("librarySort") private var sort = LibrarySort.title
    @State private var kind: WorkKind?
    @State private var search = ""

    @State private var renaming: Work?
    @State private var newName = ""
    @State private var deleting: Work?
    @State private var viewing: PageFile?
    /// The pages pushed over the Library: a book's details, and over them its files.
    @State private var path = NavigationPath()
    /// The Work each page on `path` shows, in order.
    @State private var pageWorks: [Work.ID] = []
    /// The editors of the book Works whose details are pushed, which their files share.
    @State private var editors = BookEditors()
    @State private var showingSyncDetails = false
    @State private var showingAbout = false
    @State private var choosingEPUBs = false
    @State private var showingImports = false
    #if DEBUG
    /// The launch argument (`-holdImportUntilHidden YES`) that makes fixture EPUBs wait until the import sheet is hidden.
    private static let holdImportKey = "holdImportUntilHidden"
    @State private var heldImport: CheckedContinuation<Void, Never>?
    #endif
    @State private var failure: String?

    @ScaledMetric(relativeTo: .body) private var cardWidth: CGFloat = 140

    private var shown: [Work] {
        LibraryQuery(sort: sort, kind: kind, search: search).apply(to: model.works, lastOpened: model.lastOpened)
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                switch style {
                case .grid: grid
                case .list: list
                }
            }
            .overlay { emptyState }
            .dropDestination(for: DroppedEPUB.self) { epubs, _ in
                importEPUBs(epubs.map(\.url)) {
                    for epub in epubs { try? FileManager.default.removeItem(at: epub.url.deletingLastPathComponent()) }
                }
                return !epubs.isEmpty
            }
            .refreshable { do { try await model.refresh() } catch { failure = error.localizedDescription } }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    if !showingImports && !model.imports.isEmpty {
                        ImportStatusBar(summary: model.importSummary) { showingImports = true }
                    }
                    syncIndicator
                }
            }
            .navigationTitle("Library")
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Name or author"))
            .toolbar { toolbar }
            .task { run { try await model.reload() } }
            .alert("Rename Work", isPresented: isPresented($renaming)) {
                TextField("Name", text: $newName)
                    .accessibilityIdentifier("renameField")
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    guard let work = renaming else { return }
                    run { try await model.rename(work.id, to: newName) }
                }
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .confirmationDialog(deletingPrompt, isPresented: isPresented($deleting),
                                titleVisibility: .visible, presenting: deleting) { work in
                Button("Delete", role: .destructive) { run { try await model.delete(work.id) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This removes the Work and its files from this device, your other devices and iCloud.")
            }
            .fileImporter(isPresented: $choosingEPUBs, allowedContentTypes: [.epub], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let files): importEPUBs(files)
                case .failure(let error): failure = error.localizedDescription
                }
            }
            .onOpenURL { file in importEPUBs([file]) { Self.removeInboxCopy(of: file) } }
            .alert("Something went wrong", isPresented: isPresented($failure)) {
                Button("OK") {}
            } message: {
                Text(verbatim: failure ?? "")
            }
            .navigationDestination(for: BookDetailView.Page.self) { page in
                if let editor = editors[page.id] {
                    BookDetailView(editor: editor, editors: editors, model: model, lookup: lookup)
                }
            }
            // A page popped drops its Work's editor once no page shows the Work.
            .onChange(of: path.count) {
                pageWorks = Array(pageWorks.prefix(path.count))
                editors.keep(Set(pageWorks))
            }
            .sheet(item: $viewing) { PageSheet(page: $0) }
            .sheet(isPresented: $showingSyncDetails) { SyncDetailsSheet(indicator: model.syncIndicator) }
            .sheet(isPresented: $showingAbout) { AboutSheet() }
            .sheet(isPresented: $showingImports, onDismiss: {
                if model.importSummary.isFinished { model.clearFinishedImports() }
                #if DEBUG
                heldImport?.resume()
                heldImport = nil
                #endif
            }) { ImportSheet(model: model) }
        }
    }

    private var deletingPrompt: Text {
        let name = deleting?.title ?? ""
        return Text("Delete “\(name)”?")
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: cardWidth), spacing: 16, alignment: .top)], spacing: 24) {
                ForEach(shown) { work in
                    WorkCard(work: work, model: model, open: opener(for: work), actions: actions(for: work), width: cardWidth)
                }
            }
            .padding()
        }
    }

    private var list: some View {
        List(shown) { work in
            WorkRow(work: work, model: model, open: opener(for: work), actions: actions(for: work))
                .swipeActions {
                    Button("Delete", role: .destructive) { deleting = work }
                    Button("Rename") { startRenaming(work) }
                }
        }
        .listStyle(.plain)
    }

    @ViewBuilder private var emptyState: some View {
        if model.works.isEmpty {
            if model.isLoaded {
                ContentUnavailableView {
                    Label("Your Library Is Empty", systemImage: "books.vertical")
                        .accessibilityIdentifier("emptyLibrary")
                } description: {
                    Text("Import EPUBs from Files to add them to your Library.")
                } actions: {
                    Button("Import EPUBs") { chooseEPUBs() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("emptyLibraryImport")
                }
            }
        } else if shown.isEmpty {
            Group {
                if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView.search(text: search)
                } else {
                    ContentUnavailableView {
                        Label(kind == .book ? LocalizedStringKey("No Books") : "No Comics",
                              systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text("Show all Works to see the rest of your Library.")
                    } actions: {
                        Button("Show All Works") { kind = nil }
                    }
                }
            }
            .accessibilityIdentifier("noResults")
        }
    }

    private var syncIndicator: some View {
        let indicator = model.syncIndicator
        return Button { showingSyncDetails = true } label: {
            Label(indicator.summary, systemImage: indicator.symbol)
                .font(.footnote)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .padding(.horizontal)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // Opaque, so Works scrolling behind it never lower the contrast of its text.
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .top) { Divider() }
        .accessibilityLabel(Text("iCloud: \(indicator.summary)"))
        .accessibilityHint(Text("Shows what the sync status means."))
        .accessibilityIdentifier("syncStatus")
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("About Tsuzuri", systemImage: "info.circle") { showingAbout = true }
                .accessibilityIdentifier("about")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Section("View As") {
                    Picker("View As", selection: $style) {
                        Label("Grid", systemImage: "square.grid.2x2").tag(LibraryStyle.grid)
                        Label("List", systemImage: "list.bullet").tag(LibraryStyle.list)
                    }
                    .pickerStyle(.inline)
                }
                Section("Sort By") {
                    Picker("Sort By", selection: $sort) {
                        Text("Name").tag(LibrarySort.title)
                        Text("Recently Added").tag(LibrarySort.recentlyAdded)
                        Text("Recently Opened").tag(LibrarySort.recentlyOpened)
                    }
                    .pickerStyle(.inline)
                }
                Section("Show") {
                    Picker("Show", selection: $kind) {
                        Text("All Works").tag(WorkKind?.none)
                        Text("Books").tag(WorkKind?.some(.book))
                        Text("Comics").tag(WorkKind?.some(.comic))
                    }
                    .pickerStyle(.inline)
                }
            } label: {
                Label("View Options", systemImage: kind == nil ? "line.3.horizontal.decrease.circle"
                                                               : "line.3.horizontal.decrease.circle.fill")
            }
            .accessibilityIdentifier("viewOptions")
            addButton
        }
    }

    @ViewBuilder private var addButton: some View {
        #if DEBUG
        Menu {
            Button("Import EPUBs", systemImage: "square.and.arrow.down") { chooseEPUBs() }
                .accessibilityIdentifier("importEPUBs")
            Button("Add Sample Work", systemImage: "doc.badge.plus") { run { try await addSample() } }
                .accessibilityIdentifier("addSampleWork")
        } label: {
            Label("Add", systemImage: "plus")
        }
        .accessibilityIdentifier("addWork")
        #else
        Button("Import EPUBs", systemImage: "plus") { chooseEPUBs() }
            .accessibilityIdentifier("addWork")
        #endif
    }

    private func chooseEPUBs() {
        if let fixtureEPUBs { importEPUBs(fixtureEPUBs) } else { choosingEPUBs = true }
    }

    /// Shows the import status and imports `files`, then runs `cleanup`.
    private func importEPUBs(_ files: [URL], cleanup: @escaping @MainActor () -> Void = {}) {
        guard !files.isEmpty else { return }
        showingImports = true
        Task {
            await model.importEPUBs(files, hold: holdImport)
            cleanup()
        }
    }

    /// Returns at once, except in a UI test that asked to hold its fixtures until the import sheet is hidden.
    private func holdImport() async {
        #if DEBUG
        guard fixtureEPUBs != nil, UserDefaults.standard.bool(forKey: Self.holdImportKey) else { return }
        await withCheckedContinuation { heldImport = $0 }
        #endif
    }

    /// An EPUB opened from another app arrives as a copy in Documents/Inbox, since the app doesn't open documents in
    /// place. The copy is the app's to delete once imported; any other file is left alone.
    private static func removeInboxCopy(of file: URL) {
        let inbox = URL.documentsDirectory.appending(path: "Inbox", directoryHint: .isDirectory).resolvingSymlinksInPath()
        guard file.resolvingSymlinksInPath().deletingLastPathComponent().path == inbox.path else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// Comics open at their first Page and books at their details. A Work with no Page or EPUB has nothing to open.
    private func opener(for work: Work) -> (() -> Void)? {
        switch work.kind {
        case .book:
            return work.sources.isEmpty ? nil : { push(.details, of: work.id) }
        case .comic:
            guard !(work.chapters.first?.pages.isEmpty ?? true) else { return nil }
            return {
                run {
                    let page = try await model.firstPageFile(of: work.id)
                    model.markOpened(work.id)
                    viewing = PageFile(url: page)
                }
            }
        }
    }

    private func actions(for work: Work) -> WorkActions {
        let editsContent = work.kind == .book && !work.sources.isEmpty && Device.editsContent
        return WorkActions(rename: { startRenaming(work) }, delete: { deleting = work },
                           // Pushed together, so going back from the files shows the details.
                           // Pushed together, so going back from the files shows the details.
                           editContent: editsContent ? { push(.details, .content, of: work.id) } : nil)
    }

    /// Pushes `pages` of the book Work `id`, its details with a fresh editor.
    private func push(_ pages: BookDetailView.PageKind..., of id: Work.ID) {
        for page in pages {
            switch page {
            case .details:
                editors.open(BookEditor(id, in: model))
                path.append(BookDetailView.Page(id: id))
            case .content:
                path.append(BookDetailView.ContentPage(id: id))
            }
            pageWorks.append(id)
        }
    }

    private func startRenaming(_ work: Work) {
        newName = work.title
        renaming = work
    }

    #if DEBUG
    private func addSample() async throws {
        guard let page = Bundle.main.url(forResource: "p01-vertical-grid", withExtension: "png") else {
            throw CocoaError(.fileNoSuchFile)
        }
        try await model.createSampleWork(fromPage: page, name: String(localized: "Sample Work"))
    }
    #endif

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() } catch { failure = error.localizedDescription }
        }
    }

    private func isPresented<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}

struct WorkActions {
    let rename: () -> Void
    let delete: () -> Void
    /// Opens a book Work's files, on iPad.
    var editContent: (() -> Void)?

    @ViewBuilder var buttons: some View {
        if let editContent {
            Button("Edit Content", systemImage: "doc.text", action: editContent)
        }
        Button("Rename", systemImage: "pencil", action: rename)
        Button("Delete", systemImage: "trash", role: .destructive, action: delete)
    }
}

struct WorkCard: View {
    let work: Work
    let model: LibraryModel
    let open: (() -> Void)?
    let actions: WorkActions
    /// The narrowest a card gets; the picture is drawn for it.
    let width: CGFloat
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        WorkOpener(open: open, actions: actions) {
            VStack(alignment: .leading, spacing: 8) {
                // At the largest text sizes the grid has one column; a full-width picture would push the name off screen.
                WorkPicture(work: work, model: model, showsTitle: true, maxPointSize: width * 1.5)
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? 160 : nil)
                WorkLabels(work: work)
                    .padding(.trailing, 44)
            }
        }
        .overlay(alignment: .bottomTrailing) { WorkActionsMenu(name: work.title, actions: actions) }
    }
}

struct WorkRow: View {
    let work: Work
    let model: LibraryModel
    let open: (() -> Void)?
    let actions: WorkActions
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var pictureWidth: CGFloat = 44

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            WorkOpener(open: open, actions: actions) {
                let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                                                 : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    WorkPicture(work: work, model: model, showsTitle: false, maxPointSize: pictureWidth * 1.5)
                        .frame(width: pictureWidth, height: pictureWidth * 1.5)
                    WorkLabels(work: work)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            WorkActionsMenu(name: work.title, actions: actions)
        }
    }
}

/// The part of a Work's card or row that names it: one accessibility element (`workRow`) that opens the Work where
/// it can be opened, and offers its actions through the context menu and to VoiceOver.
struct WorkOpener<Content: View>: View {
    let open: (() -> Void)?
    let actions: WorkActions
    @ViewBuilder let content: Content

    var body: some View {
        Group {
            if let open {
                Button(action: open) { content.contentShape(.rect) }
                    .buttonStyle(.plain)
            } else {
                content
                    .accessibilityElement(children: .combine)
            }
        }
        .contextMenu { actions.buttons }
        .accessibilityActions { actions.buttons }
        .accessibilityIdentifier("workRow")
    }
}

struct WorkActionsMenu: View {
    let name: String
    let actions: WorkActions

    var body: some View {
        Menu {
            actions.buttons
        } label: {
            Image(systemName: "ellipsis.circle")
                .imageScale(.large)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel(Text("Actions for “\(name)”"))
        .accessibilityIdentifier("workActions")
    }
}

struct WorkLabels: View {
    let work: Work

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: work.title)
                .font(.headline)
            Group {
                switch work.kind {
                case .book:
                    if let authors = work.book?.authors, !authors.isEmpty {
                        Text(verbatim: authors.formatted(.list(type: .and)))
                    }
                case .comic:
                    Text("\(work.chapters.reduce(0) { $0 + $1.pages.count }) Pages")
                }
            }
            .font(.subheadline)
        }
        .multilineTextAlignment(.leading)
    }
}

/// A book's cover or a comic's first Page, or while there is none, a placeholder that names the Work.
struct WorkPicture: View {
    let work: Work
    let model: LibraryModel
    let showsTitle: Bool
    let maxPointSize: CGFloat
    @Environment(\.displayScale) private var displayScale
    @State private var picture: CGImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color(uiColor: .secondarySystemFill))
            .overlay {
                if let picture {
                    Image(decorative: picture, scale: 1).resizable().scaledToFill()
                } else if showsTitle {
                    // Drawn, not laid out as text: it is part of the picture, and the Work's accessible name is in
                    // its labels. Capped so a long name still fits the picture at the largest text sizes.
                    Canvas { context, size in
                        let name = context.resolve(Text(verbatim: work.title).font(.headline))
                        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 8, dy: 8)
                        let fitted = name.measure(in: bounds.size)
                        context.draw(name, in: CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2,
                                                      width: fitted.width, height: fitted.height))
                    }
                    .multilineTextAlignment(.center)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                } else {
                    Image(systemName: work.kind == .book ? "books.vertical" : "photo.on.rectangle")
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(.rect(cornerRadius: 6))
            .accessibilityHidden(true)
            // Opening a comic downloads its first Page, which the placeholder was standing in for.
            .task(id: Request(work: work, openedAt: model.lastOpened[work.id])) {
                picture = await model.thumbnail(of: work, maxPixelSize: Int(maxPointSize * displayScale))
            }
    }

    private struct Request: Equatable {
        let work: Work
        let openedAt: Date?
    }
}

/// A downloaded Page file the Library is showing.
struct PageFile: Identifiable {
    let url: URL
    var id: URL { url }
}

struct PageSheet: View {
    let page: PageFile
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let picture = UIImage(contentsOfFile: page.url.path) {
                    Image(uiImage: picture).resizable().scaledToFit()
                        .accessibilityIdentifier("pageImage")
                }
            }
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

struct SyncDetailsSheet: View {
    let indicator: SyncIndicator
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(indicator.label, systemImage: indicator.symbol)
                        .font(.headline)
                    Text(indicator.explanation)
                }
                if let storage = indicator.storage {
                    Section("Storage") { Text(storage) }
                }
            }
            .accessibilityIdentifier("syncDetails")
            .navigationTitle("iCloud")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }
}

struct AboutSheet: View {
    var buildInfo = BuildInfo(infoDictionary: Bundle.main.infoDictionary ?? [:])
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Build \(buildInfo.buildNumber) · \(buildInfo.shortCommit)")
                        .accessibilityIdentifier("buildInfo")
                }
                Section {
                    NavigationLink("Acknowledgements") { AcknowledgementsView() }
                        .accessibilityIdentifier("acknowledgements")
                }
            }
            .navigationTitle("About Tsuzuri")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

/// The licence notices of the third-party components in the app, from the bundled copy of the repository's
/// `THIRD_PARTY_LICENSES`.
struct AcknowledgementsView: View {
    private let notices = Bundle.main.url(forResource: "THIRD_PARTY_LICENSES", withExtension: nil)
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        ScrollView {
            Text(verbatim: notices)
                .font(.footnote.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .accessibilityIdentifier("acknowledgementsText")
        }
        .navigationTitle("Acknowledgements")
    }
}

/// The editors of the book Works whose pages are pushed, by Work. A reference, so a destination a page declared keeps
/// finding the editor of the Work it is pushed for: SwiftUI keeps the first such declaration it saw (QA #65).
final class BookEditors {
    private var editors: [Work.ID: BookEditor] = [:]

    subscript(id: Work.ID) -> BookEditor? { editors[id] }
    func open(_ editor: BookEditor) { editors[editor.id] = editor }
    func keep(_ ids: Set<Work.ID>) { editors = editors.filter { ids.contains($0.key) } }
}
