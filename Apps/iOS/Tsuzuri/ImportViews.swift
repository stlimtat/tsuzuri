import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// Each chosen file's import status and the overall count. At its medium height the Library stays usable behind it,
/// and hiding it leaves the import running, with `ImportStatusBar` in its place. At the accessibility text sizes the
/// summary alone fills the medium height (or an iPad's form sheet), so there it takes the page instead.
struct ImportSheet: View {
    let model: LibraryModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            content.presentationSizing(.page)
        } else {
            content
                .presentationDetents([.medium, .large])
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
    }

    @ViewBuilder private var content: some View {
        let summary = model.importSummary
        NavigationStack {
            List {
                Section {
                    ImportStatusRow(title: summary.headline, details: summary.counts) {
                        if summary.isFinished {
                            Image(systemName: summary.refused == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(summary.refused == 0 ? .green : .orange)
                        } else {
                            ProgressView()
                        }
                    }
                    .font(.headline)
                    .accessibilityIdentifier("importSummary")
                    if !summary.isFinished {
                        ProgressView(value: Double(summary.imported + summary.refused), total: Double(summary.total))
                    }
                }
                Section {
                    ForEach(model.imports) { file in
                        ImportStatusRow(title: file.fileName, details: [file.status]) { file.icon }
                            .accessibilityIdentifier("fileImport")
                    }
                }
            }
            .navigationTitle("Import EPUBs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button(summary.isFinished ? "Done" : "Hide") { dismiss() }
                    .accessibilityIdentifier("closeImport")
            }
        }
    }
}

/// A status icon beside a line of text and the lines that explain it: the import summary, and each file's status.
struct ImportStatusRow<Icon: View>: View {
    let title: String
    let details: [String]
    @ViewBuilder let icon: Icon
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // At the accessibility text sizes the icon goes above the text, so a long explanation keeps the full width.
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                                         : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        layout {
            icon.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                ForEach(details, id: \.self) { Text($0).font(.subheadline).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

extension FileImport {
    @ViewBuilder var icon: some View {
        switch state {
        case .waiting: Image(systemName: "clock")
        case .importing: ProgressView()
        case .imported: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .refused: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

/// Stands in for the hidden import sheet at the bottom of the Library until the user has seen how the import ended.
struct ImportStatusBar: View {
    let summary: ImportSummary
    let show: () -> Void

    var body: some View {
        Button(action: show) {
            HStack(spacing: 12) {
                if summary.isFinished {
                    Image(systemName: summary.refused == 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                } else {
                    ProgressView()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.headline).fontWeight(.semibold)
                    ForEach(summary.counts, id: \.self) { Text($0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.up")
            }
            .font(.footnote)
            .padding(.vertical, 10)
            .padding(.horizontal)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .top) { Divider() }
        .accessibilityHint(Text("Shows each file’s import status."))
        .accessibilityIdentifier("importStatus")
    }
}

/// An EPUB dropped on the Library, copied out of the drag before the system removes the file it handed over.
struct DroppedEPUB: Transferable, Sendable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .epub) { received in
            let directory = URL.temporaryDirectory.appending(path: "Dropped-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let copy = directory.appending(path: received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return DroppedEPUB(url: copy)
        }
    }
}
