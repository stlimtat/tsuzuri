import BookLookup
import ComicStructure
import ContentEditor
import EPUBCore
import PhotosUI
import SwiftUI

/// A book's metadata as a form, saved only when the user says so.
struct BookDetailView: View {
    let id: Work.ID
    let model: LibraryModel
    let lookup: BookLookup
    let editor: BookEditor
    let editors: BookEditors
    @FocusState private var focus: MetadataField?
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDiscard = false
    @State private var confirmingSaveFirst = false
    /// The copy the share sheet is showing.
    @State private var sharing: SharedFile?
    /// The Apple Books guide on show.
    @State private var guide: GuidePresentation?
    /// The copy to share once the guide is closed.
    @State private var sharingAfterGuide: SharedFile?
    @AppStorage("sawBooksGuide") private var sawGuide = false
    /// A page is pushed over the details, as the files are, so their alerts would be hidden.
    @State private var isCovered = false
    /// The Work's files are open, on iPad, from the Edit Content button.
    @State private var editingContent = false

    /// A book Work's details, pushed by value.
    struct Page: Hashable { let id: Work.ID }
    /// Its files, on iPad, pushed over the details, with the details' editor from `editors`.
    struct ContentPage: Hashable { let id: Work.ID }
    enum PageKind { case details, content }

    /// The details show `editor`'s Work, whose files show the same editor from `editors`, so the two pages share one
    /// session.
    init(editor: BookEditor, editors: BookEditors, model: LibraryModel, lookup: BookLookup) {
        self.id = editor.id
        self.editor = editor
        self.editors = editors
        self.model = model
        self.lookup = lookup
    }

    var body: some View {
        Group {
            switch editor.state {
            case .opening:
                ProgressView()
            case .editing:
                MetadataForm(editor: editor, lookup: lookup, focus: $focus, share: share,
                             editContent: Device.editsContent ? { focus = nil; editingContent = true } : nil) {
                    guide = GuidePresentation(then: nil)
                }
                    .disabled(editor.isSaving)
            case .unavailable(let problem):
                ContentUnavailableView {
                    Label("This Work Can’t Be Opened", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(verbatim: problem.explanation)
                } actions: {
                    Button("Try Again") { Task { await editor.open() } }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle("Details")
        .navigationBarTitleDisplayMode(.inline)
        // Hiding the system's button also turns off the swipe back, so unsaved edits can't be swiped away.
        .navigationBarBackButtonHidden(asksBeforeLeaving)
        .toolbar { toolbar }
        .task { await editor.open() }
        .navigationDestination(isPresented: $editingContent) { BookContentView(editor: editor) }
        // The Library's Edit Content pushes the files with the details. Declared by the details, as a destination the
        // Library declared was rebuilt with the Library, ending a drag in the files. Looked up by Work: this
        // declaration may be an earlier details page's.
        .navigationDestination(for: ContentPage.self) { [editors] page in
            if let editor = editors[page.id] { BookContentView(editor: editor) }
        }
        .onAppear { isCovered = false }
        .onDisappear { isCovered = true }
        .onChange(of: model.work(id)) { Task { await editor.libraryChanged() } }
        // Edits gone back to the saved book bring in a newer version that waits.
        .onChange(of: editor.hasUnsavedChanges) { Task { await editor.libraryChanged() } }
        .onChange(of: focus) { editor.endTyping() }
        .alert("Discard your unsaved changes?", isPresented: $confirmingDiscard) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .alert(editor.canSave ? "Save Before Sharing?" : "Can’t Share Yet", isPresented: $confirmingSaveFirst) {
            if editor.canSave {
                Button("Save and Share") { Task { present(await editor.saveAndShareCopy()) } }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK") {}
            }
        } message: {
            if editor.canSave {
                Text("What you share is the saved EPUB, so your edits are saved first.")
            } else {
                Text("What you share is the saved EPUB. Fix what stops your edits from being saved, or undo them, then share.")
            }
        }
        // The guide is shown from its own value, so it knows as it opens whether a share follows.
        .sheet(item: $guide, onDismiss: {
            sharing = sharingAfterGuide
            sharingAfterGuide = nil
        }) { guide in
            BooksGuide(continuesToShare: guide.then != nil)
        }
        .sheet(item: $sharing) { file in
            ShareSheet(url: file.url) {
                sharing = nil
                BookShare.discard(file.url)
            }
                .presentationDetents([.medium, .large])
                .ignoresSafeArea()
        }
        // While the Work's files are open, their page tells of it.
        .alert(editor.notice?.headline ?? "", isPresented: Binding { editor.notice != nil && !isCovered } set: { if !$0 { editor.notice = nil } }) {
            Button("OK") {}
        } message: {
            Text(verbatim: editor.notice?.explanation ?? "")
        }
    }

    private var asksBeforeLeaving: Bool { editor.hasUnsavedChanges || editor.isSaving }

    private func share() {
        focus = nil
        guard !editor.hasUnsavedChanges else {
            confirmingSaveFirst = true
            return
        }
        Task { present(await editor.shareCopy()) }
    }

    /// Shows the share sheet with the copy, after the Apple Books guide the first time.
    private func present(_ copy: URL?) {
        guard let copy else { return }
        if sawGuide {
            sharing = SharedFile(url: copy)
        } else {
            sawGuide = true
            let file = SharedFile(url: copy)
            sharingAfterGuide = file
            guide = GuidePresentation(then: file)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if asksBeforeLeaving {
            ToolbarItem(placement: .topBarLeading) {
                Button("Library", systemImage: "chevron.backward") { confirmingDiscard = true }
                    .disabled(editor.isSaving)
                    .accessibilityIdentifier("backToLibrary")
            }
        }
        EditorToolbar(editor: editor) { focus = nil }
    }
}

private struct MetadataForm: View {
    let editor: BookEditor
    let lookup: BookLookup
    let focus: FocusState<MetadataField?>.Binding
    @State private var choosingLanguage: LanguageSlot?
    @State private var findingMetadata = false
    let share: () -> Void
    /// Opens the Work's files, where they can be edited: on iPad only.
    let editContent: (() -> Void)?
    let showGuide: () -> Void

    var body: some View {
        FormPage {
            if editor.isBehindWithEdits {
                FormSection {
                    ProblemLabel(text: Text("This Work changed on another device. When you save, that version is kept beside yours as a conflict copy."))
                        .accessibilityIdentifier("changedOnAnotherDevice")
                }
            }
            FormSection {
                Button("Find Metadata", systemImage: "magnifyingglass") {
                    focus.wrappedValue = nil
                    findingMetadata = true
                }
                .accessibilityIdentifier("findMetadata")
                // In the form, not the navigation bar, which on an iPhone has no room left beside the title.
                Button("Share EPUB", systemImage: "square.and.arrow.up", action: share)
                    .disabled(!editor.canShare)
                    .accessibilityIdentifier("shareWork")
                if let editContent {
                    Button("Edit Content", systemImage: "doc.text", action: editContent)
                        .accessibilityIdentifier("editContent")
                }
            }
            CoverSection(editor: editor)
            titles
            authors
            series
            identity
            description
            subjects
            contributors
            FormSection {
                Button("About Sharing to Apple Books", systemImage: "questionmark.circle", action: showGuide)
                    .accessibilityIdentifier("booksGuideLink")
            }
        }
        .scrollDismissesKeyboard(.immediately)
        // The review shows two covers and long descriptions side by side, which an iPad's form sheet has no room for.
        .sheet(isPresented: $findingMetadata) { FindMetadataView(editor: editor, lookup: lookup).presentationSizing(.page) }
        .sheet(item: $choosingLanguage) { slot in
            LanguagePicker { tag in
                editor.edit {
                    if slot.index < $0.languages.count { $0.languages[slot.index] = tag } else { $0.languages.append(tag) }
                }
            }
        }
    }

    // MARK: Sections

    private var titles: some View {
        FormSection {
            MetadataTextField("Title", text: text(.title, \.title), field: .title, focus: focus)
            if editor.isTitleBlank {
                ProblemLabel(text: Text("This field can’t be blank."))
                    .accessibilityIdentifier("titleProblem")
            }
            MetadataTextField("Sort Title", text: text(.sortTitle, \.sortTitle), field: .sortTitle, focus: focus)
        }
    }

    private var authors: some View {
        FormSection("Authors") {
            ForEach(editor.metadata.authors.indices, id: \.self) { index in
                EntryRow(name: element(\.authors, index)?.name ?? "", list: list(\.authors), index: index, identifier: "authorActions") {
                    MetadataTextField("Name", text: text(.authorName(index), \.authors, index, \.name),
                                      field: .authorName(index), focus: focus)
                    MetadataTextField("Sort Name", text: text(.authorSortName(index), \.authors, index, \.fileAs),
                                      field: .authorSortName(index), focus: focus)
                }
            }
            Button("Add Author", systemImage: "plus") { editor.edit { $0.authors.append(.init(name: "")) } }
                .accessibilityIdentifier("addAuthor")
        }
    }

    private var series: some View {
        FormSection {
            MetadataTextField("Series", text: Binding {
                editor.metadata.series?.name ?? ""
            } set: { name in
                editor.edit(typingIn: .seriesName) {
                    let number = $0.series?.number
                    $0.series = name.isEmpty && number == nil ? nil : .init(name: name, number: number)
                }
            }, field: .seriesName, focus: focus)
            MetadataTextField("Number", text: Binding { editor.seriesNumberText } set: { editor.setSeriesNumber($0) },
                              field: .seriesNumber, focus: focus)
                // On iPad the decimal pad is a popover, and the tap that closes it doesn't reach the next field.
                .keyboardType(.numbersAndPunctuation)
                .disabled((editor.metadata.series?.name ?? "").allSatisfy(\.isWhitespace))
            if editor.isSeriesNumberInvalid {
                ProblemLabel(text: Text("This isn’t a number. Enter one such as 2 or 2.5."))
                    .accessibilityIdentifier("seriesNumberProblem")
            }
        }
    }

    private var identity: some View {
        FormSection {
            ForEach(editor.isbnEntries) { entry in
                MetadataTextField("ISBN", text: Binding { entry.text } set: { editor.setISBN($0, at: entry.index) },
                                  field: .isbn(entry.index), focus: focus)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                switch entry.check {
                case .blank: EmptyView()
                case .valid:
                    Label { Text("Valid ISBN") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        .font(.subheadline)
                        .accessibilityIdentifier("isbnCheck")
                case .invalid:
                    ProblemLabel(text: Text("This isn’t a valid ISBN. Check each digit."))
                        .accessibilityIdentifier("isbnCheck")
                }
            }
            if let refusal = editor.refusal, refusal != .invalidCover {
                ProblemLabel(text: Text(verbatim: refusal.explanation))
                    .accessibilityIdentifier("refusal")
            }
            MetadataTextField("Publisher", text: text(.publisher, \.publisher), field: .publisher, focus: focus)
            MetadataTextField("Date", text: text(.date, \.date), field: .date, focus: focus,
                              hint: "A year, or a date such as 2026-11-30.")
                .keyboardType(.numbersAndPunctuation)
            ForEach(editor.metadata.languages.indices, id: \.self) { index in
                let tag = element(\.languages, index) ?? ""
                EntryRow(name: BookLanguage.name(of: tag), list: list(\.languages), index: index, identifier: "languageActions") {
                    Button { choosingLanguage = LanguageSlot(index: index) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            FieldLabel("Language")
                            Text(verbatim: BookLanguage.name(of: tag))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("languageField")
                }
            }
            if editor.isMissingLanguage {
                ProblemLabel(text: Text("Add at least one language."))
                    .accessibilityIdentifier("languageProblem")
            }
            Button("Add Language", systemImage: "plus") {
                choosingLanguage = LanguageSlot(index: editor.metadata.languages.count)
            }
            .accessibilityIdentifier("addLanguage")
        }
    }

    private var description: some View {
        FormSection {
            MetadataTextField("Description", text: text(.description, \.description), field: .description, focus: focus,
                              isMultiline: true)
        }
    }

    private var subjects: some View {
        FormSection("Subjects") {
            ForEach(editor.metadata.subjects.indices, id: \.self) { index in
                EntryRow(name: element(\.subjects, index) ?? "", list: list(\.subjects), index: index, identifier: "subjectActions") {
                    MetadataTextField("Subject", text: text(.subject(index), \.subjects, index, \.self),
                                      field: .subject(index), focus: focus)
                }
            }
            Button("Add Subject", systemImage: "plus") { editor.edit { $0.subjects.append("") } }
                .accessibilityIdentifier("addSubject")
        }
    }

    private var contributors: some View {
        FormSection("Contributors") {
            ForEach(editor.metadata.contributors.indices, id: \.self) { index in
                EntryRow(name: element(\.contributors, index)?.name ?? "", list: list(\.contributors), index: index,
                         identifier: "contributorActions") {
                    MetadataTextField("Name", text: text(.contributorName(index), \.contributors, index, \.name),
                                      field: .contributorName(index), focus: focus)
                    MetadataTextField("Sort Name", text: text(.contributorSortName(index), \.contributors, index, \.fileAs),
                                      field: .contributorSortName(index), focus: focus)
                    RolePicker(role: Binding {
                        element(\.contributors, index)?.role
                    } set: { role in
                        editor.edit { if $0.contributors.indices.contains(index) { $0.contributors[index].role = role } }
                    })
                }
            }
            Button("Add Contributor", systemImage: "plus") {
                editor.edit { $0.contributors.append(.init(name: "", role: MARCRelator.choices.first)) }
            }
            .accessibilityIdentifier("addContributor")
        }
    }

    // MARK: Bindings

    private typealias Path<Value> = WritableKeyPath<BookMetadata, Value> & Sendable

    private func text(_ field: MetadataField, _ path: Path<String?>) -> Binding<String> {
        Binding { editor.metadata[keyPath: path] ?? "" } set: { text in
            editor.edit(typingIn: field) { $0[keyPath: path] = text.isEmpty ? nil : text }
        }
    }

    private func text<Element>(_ field: MetadataField, _ list: Path<[Element]>, _ index: Int,
                               _ path: WritableKeyPath<Element, String> & Sendable) -> Binding<String> {
        Binding { element(list, index)?[keyPath: path] ?? "" } set: { text in
            editor.edit(typingIn: field) {
                if $0[keyPath: list].indices.contains(index) { $0[keyPath: list][index][keyPath: path] = text }
            }
        }
    }

    private func text<Element>(_ field: MetadataField, _ list: Path<[Element]>, _ index: Int,
                               _ path: WritableKeyPath<Element, String?> & Sendable) -> Binding<String> {
        Binding { element(list, index)?[keyPath: path] ?? "" } set: { text in
            editor.edit(typingIn: field) {
                if $0[keyPath: list].indices.contains(index) { $0[keyPath: list][index][keyPath: path] = text.isEmpty ? nil : text }
            }
        }
    }

    /// Nil once an undo or a removal has shortened the list under a row that SwiftUI still asks about.
    private func element<Element>(_ list: Path<[Element]>, _ index: Int) -> Element? {
        let elements = editor.metadata[keyPath: list]
        return elements.indices.contains(index) ? elements[index] : nil
    }

    private func list<Element>(_ list: Path<[Element]>) -> EntryList {
        EntryList(count: editor.metadata[keyPath: list].count) { from, to in
            editor.edit { $0[keyPath: list].swapAt(from, to) }
        } remove: { index in
            editor.edit { $0[keyPath: list].remove(at: index) }
        }
    }
}

extension MetadataField {
    /// The field's accessibility identifier. The entries of a list share one.
    fileprivate var identifier: String {
        switch self {
        case .title: "titleField"
        case .sortTitle: "sortTitleField"
        case .authorName: "authorNameField"
        case .authorSortName: "authorSortNameField"
        case .seriesName: "seriesField"
        case .seriesNumber: "seriesNumberField"
        case .isbn: "isbnField"
        case .publisher: "publisherField"
        case .date: "dateField"
        case .description: "descriptionField"
        case .subject: "subjectField"
        case .contributorName: "contributorNameField"
        case .contributorSortName: "contributorSortNameField"
        }
    }
}

/// What an `EntryRow`'s menu does to the list its entry is in.
private struct EntryList {
    let count: Int
    let swap: (Int, Int) -> Void
    let remove: (Int) -> Void
}

/// One entry of a list in the form, with a menu to move it up or down and to remove it.
private struct EntryRow<Content: View>: View {
    let name: String
    let list: EntryList
    let index: Int
    let identifier: String
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 12) { content }
            Menu {
                if index > 0 {
                    Button("Move Up", systemImage: "arrow.up") { list.swap(index, index - 1) }
                }
                if index < list.count - 1 {
                    Button("Move Down", systemImage: "arrow.down") { list.swap(index, index + 1) }
                }
                Button("Remove", systemImage: "trash", role: .destructive) { list.remove(index) }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .imageScale(.large)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel(Text("Actions for “\(name)”"))
            .accessibilityIdentifier(identifier)
        }
    }
}

/// A text field under its label, which stays in view and scales with it. Return leaves a single-line field, which wraps
/// rather than hide part of a long text.
private struct MetadataTextField: View {
    let label: LocalizedStringKey
    @Binding var text: String
    let field: MetadataField
    let focus: FocusState<MetadataField?>.Binding
    var hint: LocalizedStringKey?
    var isMultiline = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(_ label: LocalizedStringKey, text: Binding<String>, field: MetadataField, focus: FocusState<MetadataField?>.Binding,
         hint: LocalizedStringKey? = nil, isMultiline: Bool = false) {
        self.label = label
        _text = text
        self.field = field
        self.focus = focus
        self.hint = hint
        self.isMultiline = isMultiline
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FieldLabel(label).accessibilityHidden(true)
            TextField(label, text: isMultiline ? $text : $text.singleLine { if focus.wrappedValue == field { focus.wrappedValue = nil } },
                      prompt: Text(verbatim: ""), axis: .vertical)
                .focused(focus, equals: field)
                .accessibilityLabel(Text(label))
                .accessibilityIdentifier(field.identifier)
                // A wrapping field keeps its height when the text size goes down, unless it is made anew.
                .id(dynamicTypeSize)
            if let hint { Text(hint).font(.footnote) }
        }
    }
}

private struct RolePicker: View {
    @Binding var role: MARCRelator?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FieldLabel("Role").accessibilityHidden(true)
            Picker("Role", selection: $role) {
                Text("None").tag(MARCRelator?.none)
                ForEach(MARCRelator.choices + [role].compactMap { $0 }.filter { !MARCRelator.choices.contains($0) }, id: \.self) {
                    Text(verbatim: $0.name).tag(MARCRelator?.some($0))
                }
            }
            .labelsHidden()
            .tint(.primary)
            .accessibilityIdentifier("rolePicker")
        }
    }
}

private struct CoverSection: View {
    let editor: BookEditor
    @State private var picture: CGImage?
    @State private var photo: PhotosPickerItem?
    @State private var choosingFile = false
    @Environment(\.displayScale) private var displayScale
    private static let height: CGFloat = 180

    var body: some View {
        FormSection {
            Group {
                if let picture {
                    Image(decorative: picture, scale: displayScale).resizable().scaledToFit()
                        .accessibilityLabel(Text("Cover"))
                        .accessibilityHidden(false)
                } else {
                    Text("No Cover")
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: Self.height)
            .accessibilityIdentifier("cover")
            .task(id: editor.coverSource) {
                let decoded = await editor.coverPicture(maxPixelSize: Int(Self.height * displayScale))
                // A newer cover's task may already have shown its picture: an older decode that ends later mustn't
                // replace it.
                if !Task.isCancelled { picture = decoded }
            }
            if editor.refusal == .invalidCover {
                ProblemLabel(text: Text(verbatim: BookProblem.invalidCover.explanation))
            }
            PhotosPicker(selection: $photo, matching: .images) { Label("Choose from Photos", systemImage: "photo") }
                .accessibilityIdentifier("coverFromPhotos")
            Button("Choose from Files", systemImage: "folder") { choosingFile = true }
                .accessibilityIdentifier("coverFromFiles")
        }
        .onChange(of: photo) {
            guard let photo else { return }
            self.photo = nil
            Task { await editor.setCover((try? await photo.loadTransferable(type: Data.self)) ?? Data()) }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.image]) { result in
            guard case .success(let file) = result else { return }
            Task { await editor.setCover(fromFile: file) }
        }
    }
}

/// The language a `LanguagePicker` sets, by its place in the book's list; the place after the last one adds a language.
private struct LanguageSlot: Identifiable {
    let index: Int
    var id: Int { index }
}

private struct LanguagePicker: View {
    let choose: (String) -> Void
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss
    private let languages = BookLanguage.choices()

    var body: some View {
        NavigationStack {
            List(languages.filter { search.isEmpty || $0.name.localizedStandardContains(search) }, id: \.tag) { language in
                Button {
                    choose(language.tag)
                    dismiss()
                } label: {
                    Text(verbatim: language.name)
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("Language")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
        }
    }
}

/// The Apple Books guide, and the copy to share once it is closed, if any.
private struct GuidePresentation: Identifiable {
    let id = UUID()
    let then: SharedFile?
}

/// A copy of a saved EPUB that the share sheet shows.
private struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// The system's share sheet with one file. `done` runs once the user has shared it or closed the sheet.
private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    let done: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in done() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// What to know before sharing to Apple Books, which adds a copy rather than replacing the one it has. Shown on the
/// first share, and from the help link under the form.
private struct BooksGuide: View {
    /// Closing the guide goes on to the share sheet.
    let continuesToShare: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            FormPage {
                FormSection {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Apple Books Adds a New Copy").font(.headline)
                            Text("Books doesn’t replace a copy it already has. Each time you share to Books, it adds another.")
                        }
                    } icon: { Image(systemName: "plus.square.on.square") }
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Remove the Old Copy").font(.headline)
                            Text("In Books, touch and hold the old copy, then choose Remove.")
                        }
                    } icon: { Image(systemName: "trash") }
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Other Apps").font(.headline)
                            Text("Kobo, Files and other apps get the same EPUB, with your saved edits in it.")
                        }
                    } icon: { Image(systemName: "square.and.arrow.up") }
                }
            }
            .accessibilityIdentifier("booksGuide")
            .navigationTitle("Sharing to Apple Books")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(continuesToShare ? "Continue" : "Done") { dismiss() }
                        .accessibilityIdentifier("closeBooksGuide")
                }
            }
        }
    }
}
