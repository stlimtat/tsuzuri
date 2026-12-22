import EPUBCore
import SwiftUI

/// What the editor has to tell, on a page while it shows: its notice as an alert, and what blocked a save as a sheet. A
/// page another is pushed over shows neither, as they wouldn't show there, and the page on top tells of them.
private struct EditorNotices: ViewModifier {
    let editor: BookEditor
    /// Opens the file the editor's `landing` names.
    let goToLanding: () -> Void
    @State private var isCovered = false
    /// The problem chosen in the sheet, gone to once the sheet is away: under it the text can't take the keyboard.
    @State private var chosen: SaveProblem?

    func body(content: Content) -> some View {
        content
            .onAppear { isCovered = false }
            .onDisappear { isCovered = true }
            .alert(editor.notice?.headline ?? "", isPresented: Binding { editor.notice != nil && !isCovered } set: { if !$0 { editor.notice = nil } }) {
                Button("OK") {}
            } message: {
                Text(verbatim: editor.notice?.explanation ?? "")
            }
            .sheet(isPresented: Binding { !editor.saveProblems.isEmpty && !isCovered } set: { if !$0 { editor.saveProblems = [] } },
                   onDismiss: {
                guard let problem = chosen else { return }
                chosen = nil
                editor.goTo(problem)
                goToLanding()
            }) {
                SaveProblemsSheet(problems: editor.saveProblems, choose: Device.editsContent ? { chosen = $0 } : nil)
            }
    }
}

extension View {
    /// Shows what `editor` has to tell while this page is on top; `goToLanding` opens the file its `landing` names.
    func notices(of editor: BookEditor, goToLanding: @escaping () -> Void) -> some View {
        modifier(EditorNotices(editor: editor, goToLanding: goToLanding))
    }
}

/// What blocked a save: each problem's file, line and message. Choosing one closes the sheet to go to it.
private struct SaveProblemsSheet: View {
    /// As the sheet opened: the editor's list empties as it closes.
    @State private var problems: [SaveProblem]
    /// Nil where files can't be edited, on iPhone.
    let choose: ((SaveProblem) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(problems: [SaveProblem], choose: ((SaveProblem) -> Void)?) {
        _problems = State(initialValue: problems)
        self.choose = choose
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize { content.presentationSizing(.page) } else { content }
    }

    private var content: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(problems.indices, id: \.self) { index in
                        let problem = problems[index]
                        if let choose {
                            Button {
                                choose(problem)
                                dismiss()
                            } label: {
                                row(problem).contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint(Text("Opens the file at this line."))
                            .accessibilityIdentifier("saveProblem")
                        } else {
                            row(problem).accessibilityIdentifier("saveProblem")
                        }
                    }
                } header: {
                    // In the primary color: the system's grey is too faint on the grouped background.
                    Text("Nothing was saved, and your edits are still here. Fix what’s listed, then save.")
                        .font(.subheadline).foregroundStyle(Color.primary).textCase(nil)
                }
            }
            .navigationTitle("This Work Can’t Be Saved Yet")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") { dismiss() }
                    .accessibilityIdentifier("closeSaveProblems")
            }
        }
    }

    /// The icon goes above the text at the accessibility text sizes, so the text keeps the full width. All of it is in the
    /// primary color: at this size the system's grey is too faint.
    private func row(_ problem: SaveProblem) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                                         : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return layout {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(problem.path), line \(problem.line)").font(.headline)
                Text(verbatim: problem.summary)
                Text(verbatim: problem.endedMessage).font(.subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}
