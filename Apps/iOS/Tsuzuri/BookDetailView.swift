import BookLookup
import ComicStructure
import EPUBCore
import PhotosUI
import SwiftUI

/// A book's metadata as a form, saved only when the user says so.
struct BookDetailView: View {
    let id: Work.ID
    let model: LibraryModel
    let lookup: BookLookup
    @State private var editor: BookEditor
    @FocusState private var focus: MetadataField?
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDiscard = false

    init(id: Work.ID, model: LibraryModel, lookup: BookLookup) {
        self.id = id
        self.model = model
        self.lookup = lookup
        _editor = State(initialValue: BookEditor(id, in: model))
    }

    var body: some View {
        Group {
            switch editor.state {
            case .opening:
                ProgressView()
            case .editing:
                MetadataForm(editor: editor, lookup: lookup, focus: $focus)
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
        .onChange(of: model.work(id)) { Task { await editor.libraryChanged() } }
        .onChange(of: focus) { editor.endTyping() }
        .alert("Discard your unsaved changes?", isPresented: $confirmingDiscard) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
        .alert(editor.notice?.headline ?? "", isPresented: Binding { editor.notice != nil } set: { if !$0 { editor.notice = nil } }) {
            Button("OK") {}
        } message: {
            Text(verbatim: editor.notice?.explanation ?? "")
        }
    }

    private var asksBeforeLeaving: Bool { editor.hasUnsavedChanges || editor.isSaving }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if asksBeforeLeaving {
            ToolbarItem(placement: .topBarLeading) {
                Button("Library", systemImage: "chevron.backward") { confirmingDiscard = true }
                    .disabled(editor.isSaving)
                    .accessibilityIdentifier("backToLibrary")
            }
        }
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
                        focus = nil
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

private struct MetadataForm: View {
    let editor: BookEditor
    let lookup: BookLookup
    let focus: FocusState<MetadataField?>.Binding
    @State private var choosingLanguage: LanguageSlot?
    @State private var findingMetadata = false

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                FormSection {
                    Button("Find Metadata", systemImage: "magnifyingglass") {
                        focus.wrappedValue = nil
                        findingMetadata = true
                    }
                    .accessibilityIdentifier("findMetadata")
                }
                CoverSection(editor: editor)
                titles
                authors
                series
                identity
                description
                subjects
                contributors
            }
            .padding()
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .modifier(HardTopEdge())
        // Opaque down to the screen's edge, so no text fades out under the home indicator.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: 0).background(Color(uiColor: .systemGroupedBackground))
        }
        .scrollDismissesKeyboard(.immediately)
        .labelStyle(FormLabelStyle())
        .sheet(isPresented: $findingMetadata) { FindMetadataView(editor: editor, lookup: lookup) }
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

/// Covers what scrolls under the navigation bar, so its text never shows through the bar's buttons.
private struct HardTopEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) { content.scrollEdgeEffectStyle(.hard, for: .top) } else { content }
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

/// Labels without their icons at the accessibility text sizes, where text wrapping around an icon is cut off.
private struct FormLabelStyle: LabelStyle {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeBody(configuration: Configuration) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                configuration.title
            } else {
                // The tint is too light for text this small.
                Label { configuration.title.foregroundStyle(Color.primary) } icon: { configuration.icon }
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
    }
}

/// A group of rows under an optional name. The rows are all there all the time, where a `Form` makes and drops them as
/// they scroll, so a text field keeps its state and assistive technologies can reach every row at any text size.
private struct FormSection<Content: View>: View {
    let name: LocalizedStringKey?
    let content: Content

    init(_ name: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.name = name
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let name {
                Text(name).font(.headline).padding(.horizontal).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 10) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        row.frame(maxWidth: .infinity, alignment: .leading)
                        if row.id != rows.last?.id { Divider() }
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 24))
        }
    }
}

private struct FieldLabel: View {
    let label: LocalizedStringKey
    init(_ label: LocalizedStringKey) { self.label = label }

    var body: some View {
        Text(label).font(.subheadline.weight(.semibold))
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
            TextField(label, text: isMultiline ? $text : singleLine, prompt: Text(verbatim: ""), axis: .vertical)
                .focused(focus, equals: field)
                .accessibilityLabel(Text(label))
                .accessibilityIdentifier(field.identifier)
                // A wrapping field keeps its height when the text size goes down, unless it is made anew.
                .id(dynamicTypeSize)
            if let hint { Text(hint).font(.footnote) }
        }
    }

    private var singleLine: Binding<String> {
        Binding { text } set: { new in
            guard new.contains(where: \.isNewline) else { return text = new }
            text = new.split(whereSeparator: \.isNewline).joined(separator: " ")
            if focus.wrappedValue == field { focus.wrappedValue = nil }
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

private struct ProblemLabel: View {
    let text: Text

    var body: some View {
        Label { text } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            .font(.subheadline)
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
