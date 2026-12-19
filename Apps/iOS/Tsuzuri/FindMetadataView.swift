import AVFoundation
import BookLookup
import ContentEditor
import EPUBCore
import SwiftUI
import VisionKit

/// The Find metadata sheet: looks a book up by ISBN, barcode, or name and author, lists the candidates, and reviews
/// the one the user picks before any of it reaches the form.
struct FindMetadataView: View {
    let editor: BookEditor
    @State private var finder: MetadataFinder
    /// The candidate under review, by its place in the list.
    @State private var reviewing: Int?
    @State private var readingBarcode = false
    @Environment(\.dismiss) private var dismiss
    private static let results = "results"
    /// The search under way is one the user started, so its result is scrolled into view.
    @State private var revealsResult = false

    init(editor: BookEditor, lookup: BookLookup) {
        self.editor = editor
        _finder = State(initialValue: MetadataFinder(lookup: lookup, metadata: editor.metadata))
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { page in
                FormPage {
                    // First, so the sheet opens on what leaves the device, which every way of searching shares.
                    Text("Tsuzuri asks Open Library, and openBD for Japanese ISBNs. Only the ISBN, or the name and author you search for, leaves this device.")
                        .font(.footnote)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .accessibilityIdentifier("lookupPrivacy")
                    isbnSection
                    nameSection
                    results.id(Self.results)
                }
                .scrollDismissesKeyboard(.interactively)
                // At the larger text sizes the result of a search the user starts is below the screen's edge. The one
                // the sheet starts as it opens stays put, so the line above about what is sent stays in view.
                .onChange(of: finder.phase) {
                    guard revealsResult else { return }
                    switch finder.phase {
                    case .found, .failed:
                        page.scrollTo(Self.results, anchor: .top)
                        revealsResult = false
                    case .idle, .searching: break
                    }
                }
            }
            .navigationTitle("Find Metadata")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("cancelLookup")
                }
            }
            .navigationDestination(item: $reviewing) { index in
                if case .found(let candidates, _, _) = finder.phase, candidates.indices.contains(index) {
                    MetadataReviewView(editor: editor, finder: finder, candidate: candidates[index]) { dismiss() }
                }
            }
            .task { await finder.start() }
            .sheet(isPresented: $readingBarcode) {
                BarcodeReader { isbn in
                    readingBarcode = false
                    finder.isbnText = isbn
                    find { await finder.findByISBN() }
                }
            }
        }
    }

    /// Starts a search the user asked for.
    private func find(_ search: @escaping () async -> Void) {
        revealsResult = true
        Task { await search() }
    }

    private var isbnSection: some View {
        FormSection("ISBN") {
            LookupField("ISBN", text: $finder.isbnText, identifier: "lookupISBN") { find { await finder.findByISBN() } }
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            if finder.isbnCheck == .invalid {
                ProblemLabel(text: Text("This isn’t a valid ISBN.")).accessibilityIdentifier("lookupISBNProblem")
            }
            Button("Find by ISBN", systemImage: "magnifyingglass") { find { await finder.findByISBN() } }
                .disabled(!finder.canFindByISBN)
                .accessibilityIdentifier("findByISBN")
            if BarcodeReader.isSupported {
                Button("Read Barcode", systemImage: "barcode.viewfinder") { readingBarcode = true }
                    .disabled(finder.phase == .searching)
                    .accessibilityIdentifier("readBarcode")
            }
        }
    }

    private var nameSection: some View {
        FormSection("Name and Author") {
            LookupField("Title", text: $finder.title, identifier: "lookupTitle") { find { await finder.search() } }
            LookupField("Author", text: $finder.author, identifier: "lookupAuthor") { find { await finder.search() } }
            Button("Search by Name and Author", systemImage: "magnifyingglass") { find { await finder.search() } }
                .disabled(!finder.canSearch)
                .accessibilityIdentifier("searchByName")
        }
    }

    @ViewBuilder private var results: some View {
        switch finder.phase {
        case .idle:
            EmptyView()
        case .searching:
            FormSection {
                ProgressView("Searching…").frame(maxWidth: .infinity, minHeight: 44).accessibilityIdentifier("lookupProgress")
            }
        case .failed(let error):
            FormSection {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: error.headline).font(.headline)
                    Text(verbatim: error.explanation)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("lookupMessage")
            }
        case .found(let candidates, let warning, let byName):
            FormSection("Matches") {
                if warning != nil {
                    ProblemLabel(text: Text("openBD didn’t answer, so these come from Open Library."))
                        .accessibilityIdentifier("lookupWarning")
                }
                if byName {
                    Text("No catalog knows this ISBN. These editions match the name and author above, each with its own ISBN.")
                        .accessibilityIdentifier("lookupByName")
                }
                ForEach(candidates.indices, id: \.self) { index in
                    Button { reviewing = index } label: { CandidateRow(candidate: candidates[index], finder: finder) }
                        .accessibilityIdentifier("candidate")
                }
            }
        }
    }
}

/// A search field under its label. It wraps rather than hide part of a long name, and Return searches instead of starting
/// a new line.
private struct LookupField: View {
    let label: LocalizedStringKey
    @Binding var text: String
    let identifier: String
    let submit: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(_ label: LocalizedStringKey, text: Binding<String>, identifier: String, submit: @escaping () -> Void) {
        self.label = label
        _text = text
        self.identifier = identifier
        self.submit = submit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FieldLabel(label).accessibilityHidden(true)
            TextField(label, text: $text.singleLine { focused = false; submit() }, prompt: Text(verbatim: ""), axis: .vertical)
                .focused($focused)
                .submitLabel(.search)
                .accessibilityLabel(Text(label))
                .accessibilityIdentifier(identifier)
                // A wrapping field keeps its height when the text size goes down, unless it is made anew.
                .id(dynamicTypeSize)
        }
    }
}

/// A candidate as the list shows it: its cover, name, authors, publisher, year and ISBN.
private struct CandidateRow: View {
    let candidate: MetadataCandidate
    let finder: MetadataFinder
    @State private var cover: CGImage?
    @Environment(\.displayScale) private var displayScale
    private static let coverHeight: CGFloat = 72

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let cover {
                    Image(decorative: cover, scale: displayScale).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo").foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            .frame(width: Self.coverHeight * 2 / 3, height: Self.coverHeight)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: candidate.metadata.title ?? "").font(.headline)
                if !candidate.metadata.authors.isEmpty {
                    Text(verbatim: candidate.metadata.authors.map(\.name).joined(separator: ", "))
                }
                let edition = [candidate.metadata.publisher, candidate.year.map(String.init)].compactMap { $0 }
                if !edition.isEmpty {
                    Text(verbatim: edition.joined(separator: " · ")).font(.subheadline)
                }
                if let isbn = candidate.metadata.identifiers.first(where: \.isISBN)?.isbnText {
                    Text("ISBN \(isbn)").font(.subheadline)
                }
            }
            // In a button, the primary style is its tint, which is too light for text.
            .foregroundStyle(Color.primary)
            .multilineTextAlignment(.leading)
        }
        .accessibilityElement(children: .combine)
        .task(id: candidate.coverURL) {
            cover = await Picture.decoded(finder.cover(of: candidate), maxPixelSize: Int(Self.coverHeight * displayScale))
        }
    }
}

/// One candidate's fields against the book's, each with a switch that takes it; Apply puts the taken ones in the form.
private struct MetadataReviewView: View {
    let editor: BookEditor
    let finder: MetadataFinder
    let candidate: MetadataCandidate
    let done: () -> Void
    @State private var review: MetadataReview?

    var body: some View {
        Group {
            if let review {
                FormPage {
                    FormSection {
                        ForEach(review.rows) { row in
                            Toggle(isOn: Binding { row.isTaken } set: { self.review?.setTaken(row.field, $0) }) {
                                ReviewRowLabel(row: row, editor: editor, foundCover: review.foundCover)
                            }
                            .disabled(row.isUnchanged)
                            .accessibilityIdentifier("take-\(row.field)")
                        }
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Review")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") {
                    guard let review else { return }
                    editor.apply(review)
                    done()
                }
                .disabled(!(review?.takesAnything ?? false))
                .accessibilityIdentifier("applyLookup")
            }
        }
        .task {
            let cover = await finder.cover(of: candidate)
            review = MetadataReview(current: editor.metadata, candidate: candidate, foundCover: cover)
        }
    }
}

private struct ReviewRowLabel: View {
    let row: MetadataReview.Row
    let editor: BookEditor
    let foundCover: BookMetadata.CoverImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(row.field.label).font(.headline)
            if row.field == .cover {
                ReviewCovers(editor: editor, found: foundCover)
            } else if row.isUnchanged {
                Text(verbatim: row.found).lineLimit(6)
            } else {
                value("Current", row.current.isEmpty ? String(localized: "None") : row.current)
                value("Found", row.found)
            }
            if row.isUnchanged {
                Label("Unchanged", systemImage: "equal.circle").font(.subheadline)
            }
        }
    }

    private func value(_ name: LocalizedStringKey, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name).font(.subheadline.weight(.semibold))
            Text(verbatim: text).lineLimit(6)
        }
    }
}

/// The book's cover and the found one, side by side.
private struct ReviewCovers: View {
    let editor: BookEditor
    let found: BookMetadata.CoverImage?
    @State private var current: CGImage?
    @State private var foundPicture: CGImage?
    @Environment(\.displayScale) private var displayScale
    private static let height: CGFloat = 140

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        layout { covers }
        .task {
            let size = Int(Self.height * displayScale)
            current = await editor.coverPicture(maxPixelSize: size)
            foundPicture = await Picture.decoded(found, maxPixelSize: size)
        }
    }

    @ViewBuilder private var covers: some View {
        cover("Current", current)
        cover("Found", foundPicture)
    }

    private func cover(_ name: LocalizedStringKey, _ picture: CGImage?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.subheadline.weight(.semibold))
            if let picture {
                Image(decorative: picture, scale: displayScale).resizable().scaledToFit()
                    .frame(maxHeight: Self.height)
            } else {
                Text("No Cover")
            }
        }
    }
}

extension MetadataReview.Field {
    var label: LocalizedStringKey {
        switch self {
        case .cover: "Cover"
        case .title: "Title"
        case .sortTitle: "Sort Title"
        case .authors: "Authors"
        case .isbn: "ISBN"
        case .publisher: "Publisher"
        case .date: "Date"
        case .languages: "Languages"
        case .description: "Description"
        case .subjects: "Subjects"
        case .contributors: "Contributors"
        }
    }
}

/// The camera, reading the EAN-13 barcode that prints a book's ISBN. Only on devices whose camera VisionKit can read
/// with; the Find metadata sheet hides it elsewhere.
private struct BarcodeReader: View {
    static var isSupported: Bool { DataScannerViewController.isSupported }

    let read: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    /// Whether the user has been asked for the camera, which VisionKit leaves to the app.
    @State private var asked = AVCaptureDevice.authorizationStatus(for: .video) != .notDetermined
    @State private var failed = false

    var body: some View {
        NavigationStack {
            Group {
                if !asked {
                    ProgressView()
                } else if DataScannerViewController.isAvailable && !failed {
                    Camera(read: read) { failed = true }.ignoresSafeArea()
                } else {
                    ContentUnavailableView("The Camera Isn’t Available", systemImage: "camera",
                                           description: Text("Allow Tsuzuri to use the camera in Settings, or type the ISBN."))
                }
            }
            .navigationTitle("Read Barcode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task {
                guard !asked else { return }
                _ = await AVCaptureDevice.requestAccess(for: .video)
                asked = true
            }
        }
    }

    private struct Camera: UIViewControllerRepresentable {
        let read: (String) -> Void
        /// The camera wouldn't start.
        let failed: () -> Void

        func makeUIViewController(context: Context) -> DataScannerViewController {
            let reader = DataScannerViewController(
                recognizedDataTypes: [.barcode(symbologies: [.ean13])], qualityLevel: .balanced,
                isHighlightingEnabled: true)
            reader.delegate = context.coordinator
            do { try reader.startScanning() } catch { Task { @MainActor in failed() } }
            return reader
        }

        func updateUIViewController(_ reader: DataScannerViewController, context: Context) {}

        static func dismantleUIViewController(_ reader: DataScannerViewController, coordinator: Coordinator) {
            reader.stopScanning()
        }

        func makeCoordinator() -> Coordinator { Coordinator(read: read) }

        @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
            let read: (String) -> Void
            private var done = false

            init(read: @escaping (String) -> Void) { self.read = read }

            /// Takes the first barcode that is an ISBN, once.
            func dataScanner(_ reader: DataScannerViewController, didAdd added: [RecognizedItem], allItems: [RecognizedItem]) {
                guard !done else { return }
                for case .barcode(let barcode) in added {
                    guard let payload = barcode.payloadStringValue, let isbn = ISBN(payload) else { continue }
                    done = true
                    read(isbn.digits)
                    return
                }
            }
        }
    }
}
