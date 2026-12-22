#if canImport(Runestone)
@preconcurrency import Runestone
import SwiftUI
import UIKit

/// The code editor (#53, #67): a file's text with line numbers, highlighted for its language in the light or dark
/// appearance, with the line of the first markup problem marked. Text is typed as it is: quotes don't turn curly nor
/// two hyphens into a dash.
///
/// The session's undo is the only one: Command-Z, Shift-Command-Z, a shake and the three-finger swipes run `undo` and
/// `redo`, and text set from elsewhere, as an undo sets it, leaves no stale steps behind.
public struct CodeEditor: UIViewRepresentable {
    @Binding var text: String
    let language: CodeLanguage?
    /// What VoiceOver calls the text, such as the file's name.
    let label: String
    let isEditable: Bool
    /// The 1-based line to mark, or nil for none.
    let markedLine: Int?
    /// The 1-based line to put the cursor on, ready to type, or nil to leave it; `wentTo` is told once it's there.
    let goTo: Int?
    let wentTo: () -> Void
    /// The session's undo and redo, and whether each has a step to take.
    let undo: () -> Void
    let redo: () -> Void
    let canUndo: Bool
    let canRedo: Bool
    /// The text comes from an undo or redo, which the cursor follows; it stays put for a change made elsewhere.
    let isStep: Bool
    /// Told the 1-based line the cursor is on as it moves.
    let cursorLine: (Int) -> Void

    public init(text: Binding<String>, language: CodeLanguage?, label: String, isEditable: Bool, markedLine: Int?,
                goTo: Int? = nil, wentTo: @escaping () -> Void = {},
                undo: @escaping () -> Void, redo: @escaping () -> Void, canUndo: Bool, canRedo: Bool, isStep: Bool = false,
                cursorLine: @escaping (Int) -> Void = { _ in }) {
        _text = text
        self.language = language
        self.label = label
        self.isEditable = isEditable
        self.markedLine = markedLine
        self.goTo = goTo
        self.wentTo = wentTo
        self.undo = undo
        self.redo = redo
        self.canUndo = canUndo
        self.canRedo = canRedo
        self.isStep = isStep
        self.cursorLine = cursorLine
    }

    /// A text view whose undo is the session's. UIKit gives Command-Z, Shift-Command-Z, a shake and the three-finger
    /// swipes to the undo manager of the text inside, Runestone's own, which can't be replaced. So that undo manager
    /// holds no step of Runestone's: just one that runs the session's undo, and one that runs its redo, set again each
    /// time the text or the session's steps change.
    public final class EditorView: TextView {
        var undo: () -> Void = {}
        var redo: () -> Void = {}
        private var mirrored: (canUndo: Bool, canRedo: Bool)?
        private var laidOut = CGSize.zero
        /// The 1-based line to go to once the view is on screen and laid out: a file just opened is neither.
        private var destination: (line: Int, arrived: () -> Void)?

        /// How far down the view a line gone to is, of the view's height.
        static let landingHeight: CGFloat = 1 / 6

        public override init(frame: CGRect) {
            super.init(frame: frame)
            // So the last line can be that far up too, clear of the keyboard and of a note over the text's foot.
            verticalOverscrollFactor = 1 - Self.landingHeight
        }

        required init?(coder: NSCoder) { fatalError("Not made from a nib") }

        /// The text inside, which accessibility reads as a text view; the view around it only scrolls.
        var textInput: UIView? { subviews.first { $0 is UIKeyInput } }

        /// Shows `new`, text from elsewhere such as an undo, by replacing only what differs: setting the whole text drops
        /// the heights of its lines, which far down a long file leaves nothing in sight. When `followingChange`, the cursor
        /// goes after the change, in sight; else it stays on its text. The steps left are the session's.
        func show(_ new: String, followingChange: Bool, canUndo: Bool, canRedo: Bool) {
            // Runestone records the replacement as a step of its own.
            defer { mirror(canUndo: canUndo, canRedo: canRedo, force: true) }
            let offset = contentOffset
            var place = selectedRange
            let (old, new) = (text as NSString, new as NSString)
            var (start, oldEnd, newEnd) = (0, old.length, new.length)
            while start < min(oldEnd, newEnd), old.character(at: start) == new.character(at: start) { start += 1 }
            while oldEnd > start, newEnd > start, old.character(at: oldEnd - 1) == new.character(at: newEnd - 1) {
                (oldEnd, newEnd) = (oldEnd - 1, newEnd - 1)
            }
            // Text added or taken beside more that starts the same could be either's: it is the cursor's.
            var (atCursor, isAlike) = (0, true)
            while isAlike, oldEnd - atCursor > place.upperBound {
                let before = start - atCursor - 1
                isAlike = before >= 0 && (start == oldEnd && old.character(at: before) == new.character(at: newEnd - atCursor - 1)
                    || start == newEnd && old.character(at: before) == old.character(at: oldEnd - atCursor - 1))
                if isAlike { atCursor += 1 }
            }
            if isAlike { (start, oldEnd, newEnd) = (start - atCursor, oldEnd - atCursor, newEnd - atCursor) }
            // Whole characters: half of an emoji's surrogate pair, or of a CR LF, isn't text of its own.
            func isInsideACharacter(_ place: Int) -> Bool {
                place < old.length && old.rangeOfComposedCharacterSequence(at: place).location != place
            }
            if isInsideACharacter(start) { start = old.rangeOfComposedCharacterSequence(at: start).location }
            if isInsideACharacter(oldEnd) { oldEnd = old.rangeOfComposedCharacterSequence(at: oldEnd).upperBound }
            let range = NSRange(location: start, length: oldEnd - start)
            let end = new.length - (old.length - range.upperBound)
            if range.location <= end {
                replace(range, withText: new.substring(with: NSRange(location: range.location, length: end - range.location)))
            }
            // Runestone rewrites line breaks as it replaces text; the session's stay as they are.
            if text as NSString != new { text = new as String }
            if followingChange {
                place = NSRange(location: end, length: 0)
            } else if place.location >= range.upperBound {
                place.location += new.length - old.length
            } else if place.upperBound > range.location {
                place = NSRange(location: min(place.location, range.location), length: 0)
            }
            layoutIfNeeded()
            selectedRange = place
            contentOffset = offset
            if followingChange { scrollRangeToVisible(place) }
        }

        /// Runestone leaves a mark where its line wrapped before the width, the font or the margin changed.
        func markAgain() {
            let marks = highlightedRanges
            highlightedRanges = []
            highlightedRanges = marks
        }

        /// Puts the cursor at the start of the 1-based `line`, or of the last line when the text is shorter, with the line in
        /// the upper part of the view, clear of the keyboard that comes up. Calls `arrived` once there.
        func go(toLine line: Int, arrived: @escaping () -> Void) {
            guard destination?.line != line else { return }
            destination = (line, arrived)
            setNeedsLayout()
        }

        public override func layoutSubviews() {
            super.layoutSubviews()
            if bounds.width != laidOut.width { markAgain() }
            // Runestone keeps the room below the last line that the old height gave, until the factor is set again.
            if bounds.height != laidOut.height { verticalOverscrollFactor = 1 - Self.landingHeight }
            laidOut = bounds.size
            // After the layout, and after the SwiftUI update that led to it, whose state `arrived` changes.
            if destination != nil { DispatchQueue.main.async { [weak self] in self?.goToDestination() } }
        }

        private func goToDestination() {
            guard window != nil, bounds.height > 0, let (line, arrived) = destination else { return }
            destination = nil
            let lines = BookPreview.line(atUTF16Offset: text.utf16.count, in: text)
            let start = CodeLanguage.range(ofLine: min(max(line, 1), lines), in: text)?.location ?? 0
            // Runestone loses the caret when the selection moves under a first responder.
            resignFirstResponder()
            becomeFirstResponder()
            let place = NSRange(location: start, length: 0)
            scrollRangeToVisible(place)
            selectedRange = place
            layoutIfNeeded()
            if let position = selectedTextRange?.start {
                let top = caretRect(for: position).minY - bounds.height * Self.landingHeight
                let end = max(contentSize.height + adjustedContentInset.bottom - bounds.height, -adjustedContentInset.top)
                contentOffset.y = min(max(top, -adjustedContentInset.top), end)
            }
            arrived()
        }

        /// Shows the session's steps in the undo manager, unless it still holds them: `force` after Runestone recorded
        /// typing of its own. Setting the text clears the undo manager, so the steps then go back in.
        func mirror(canUndo: Bool, canRedo: Bool, force: Bool = false) {
            guard let manager = undoManager, !manager.isUndoing, !manager.isRedoing else { return }
            let held = mirrored.map { $0 == (canUndo, canRedo) } == true
                && manager.canUndo == canUndo && manager.canRedo == canRedo
            guard force || !held else { return }
            mirrored = (canUndo, canRedo)
            // Runestone keeps the group of the last typing open for a second.
            while manager.groupingLevel > 0 { manager.endUndoGrouping() }
            manager.removeAllActions()
            if canUndo { register(in: manager) { $0.step(\.undo) } }
            if canRedo {
                // A step goes on the redo stack only as it is registered during an undo: this one's.
                // An undo runs in a group of its own, so the redo step is registered without one.
                register(in: manager) { view in manager.registerUndo(withTarget: view) { $0.step(\.redo) } }
                manager.undo()
            }
        }

        private func register(in manager: UndoManager, _ action: @escaping (EditorView) -> Void) {
            manager.beginUndoGrouping()
            manager.registerUndo(withTarget: self, handler: action)
            manager.endUndoGrouping()
        }

        /// Runs the session's undo or redo once UIKit's undo is done with the step, then shows the steps it leaves.
        private func step(_ action: KeyPath<EditorView, () -> Void>) {
            mirrored = nil
            DispatchQueue.main.async { [weak self] in self?[keyPath: action]() }
        }
    }

    public func makeUIView(context: Context) -> EditorView {
        let view = EditorView()
        (view.undo, view.redo) = (undo, redo)
        view.editorDelegate = context.coordinator
        view.showLineNumbers = true
        view.lineSelectionDisplayType = .line
        view.isLineWrappingEnabled = true
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.backgroundColor = .systemBackground
        view.textContainerInset = UIEdgeInsets(top: 12, left: 4, bottom: 12, right: 8)
        view.gutterLeadingPadding = 8
        show(text, in: view, context: context)
        view.mirror(canUndo: canUndo, canRedo: canRedo, force: true)
        view.textInput?.accessibilityIdentifier = "fileText"
        view.textInput?.accessibilityLabel = label
        return view
    }

    public func updateUIView(_ view: EditorView, context: Context) {
        (view.undo, view.redo) = (undo, redo)
        context.coordinator.steps = (canUndo, canRedo)
        context.coordinator.text = $text
        context.coordinator.cursorLine = cursorLine
        if language != context.coordinator.language {
            // Another file, in a view SwiftUI kept: its text and grammar from the start.
            show(text, in: view, context: context)
        } else if CodeTheme.Appearance(context.environment) != context.coordinator.appearance {
            let theme = CodeTheme(context.environment)
            context.coordinator.appearance = theme.appearance
            view.theme = theme
            view.markAgain()
        }
        // Only text from elsewhere, such as an undo. Told of the cursor's move, the coordinator would change the state
        // SwiftUI is updating from.
        if view.text != text {
            context.coordinator.isSettingText = true
            view.show(text, followingChange: isStep, canUndo: canUndo, canRedo: canRedo)
            context.coordinator.isSettingText = false
        }
        view.isEditable = isEditable
        view.textInput?.accessibilityLabel = label
        view.mirror(canUndo: canUndo, canRedo: canRedo)
        let marked = markedLine.flatMap { CodeLanguage.range(ofLine: $0, in: view.text) }
            .map { HighlightedRange(id: "markupProblem", range: $0, color: .systemRed.withAlphaComponent(0.25)) }
        if view.highlightedRanges.first?.range != marked?.range {
            view.highlightedRanges = marked.map { [$0] } ?? []
        }
        if let goTo { view.go(toLine: goTo, arrived: wentTo) }
    }

    /// Shows `text` with the language's grammar and the theme for the appearance, as a file just opened.
    private func show(_ text: String, in view: EditorView, context: Context) {
        let theme = CodeTheme(context.environment)
        context.coordinator.appearance = theme.appearance
        context.coordinator.language = language
        context.coordinator.isSettingText = true
        defer { context.coordinator.isSettingText = false }
        if let language {
            view.setState(TextViewState(text: text, theme: theme, language: Grammars.language(language),
                                        languageProvider: Grammars.shared))
        } else {
            view.setState(TextViewState(text: text, theme: theme))
        }
    }

    public func makeCoordinator() -> Coordinator { Coordinator(text: $text, cursorLine: cursorLine) }

    @MainActor public final class Coordinator: @preconcurrency TextViewDelegate {
        var text: Binding<String>
        var cursorLine: (Int) -> Void
        var isSettingText = false
        var appearance: CodeTheme.Appearance?
        var language: CodeLanguage?
        var steps = (canUndo: false, canRedo: false)

        init(text: Binding<String>, cursorLine: @escaping (Int) -> Void) { (self.text, self.cursorLine) = (text, cursorLine) }

        public func textViewDidChange(_ view: TextView) {
            guard !isSettingText else { return }
            // Once Runestone has recorded the typing as a step of its own, which it may do after telling of it.
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view = view as? EditorView else { return }
                view.mirror(canUndo: self.steps.canUndo, canRedo: self.steps.canRedo, force: true)
            }
            text.wrappedValue = view.text
        }

        public func textViewDidChangeGutterWidth(_ view: TextView) { (view as? EditorView)?.markAgain() }

        public func textViewDidChangeSelection(_ view: TextView) {
            guard !isSettingText else { return }
            cursorLine(BookPreview.line(atUTF16Offset: view.selectedRange.location, in: view.text))
        }
    }
}

/// The grammars as Runestone reads them, made once: preparing a language compiles its queries. Runestone may ask for an
/// injected language while it parses, which it can do off the main thread, so the cache is locked.
final class Grammars: TreeSitterLanguageProvider, @unchecked Sendable {
    static let shared = Grammars()
    private let lock = NSLock()
    private var made: [CodeLanguage: TreeSitterLanguage] = [:]

    static func language(_ language: CodeLanguage) -> TreeSitterLanguage { shared.language(language) }

    private func language(_ language: CodeLanguage) -> TreeSitterLanguage {
        lock.withLock {
            if let made = made[language] { return made }
            let new = TreeSitterLanguage(language.grammar, highlightsQuery: .init(string: language.highlightsQuery),
                                         injectionsQuery: language.injectionsQuery.map { .init(string: $0) })
            made[language] = new
            return new
        }
    }

    /// CSS in an XHTML `<style>`; the scripts a page may have aren't highlighted.
    func treeSitterLanguage(named languageName: String) -> TreeSitterLanguage? {
        guard let language = CodeLanguage(rawValue: languageName), language == .css else { return nil }
        return self.language(language)
    }
}

/// The editor's colors and font, resolved for one appearance and text size.
final class CodeTheme: Runestone.Theme {
    struct Appearance: Equatable {
        let isDark: Bool
        let size: DynamicTypeSize

        init(_ environment: EnvironmentValues) {
            (isDark, size) = (environment.colorScheme == .dark, environment.dynamicTypeSize)
        }
    }

    let appearance: Appearance
    let font: UIFont
    let lineNumberFont: UIFont
    private let traits: UITraitCollection

    @MainActor init(_ environment: EnvironmentValues) {
        appearance = Appearance(environment)
        let (isDark, size) = (appearance.isDark, UIContentSizeCategory(appearance.size))
        traits = UITraitCollection { traits in
            traits.userInterfaceStyle = isDark ? .dark : .light
            traits.preferredContentSizeCategory = size
        }
        let base = UIFont.monospacedSystemFont(ofSize: 17, weight: .regular)
        font = UIFontMetrics(forTextStyle: .body).scaledFont(for: base, compatibleWith: traits)
        lineNumberFont = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .monospacedDigitSystemFont(ofSize: 14, weight: .regular), compatibleWith: traits)
    }

    private func resolve(_ color: UIColor) -> UIColor { color.resolvedColor(with: traits) }
    private func pair(_ light: UInt32, _ dark: UInt32) -> UIColor {
        func color(_ hex: UInt32) -> UIColor {
            UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        return color(appearance.isDark ? dark : light)
    }

    var textColor: UIColor { resolve(.label) }
    var gutterBackgroundColor: UIColor { resolve(.secondarySystemBackground) }
    var gutterHairlineColor: UIColor { resolve(.separator) }
    var lineNumberColor: UIColor { resolve(.secondaryLabel) }
    var selectedLineBackgroundColor: UIColor { resolve(.secondarySystemBackground) }
    var selectedLinesLineNumberColor: UIColor { resolve(.label) }
    var selectedLinesGutterBackgroundColor: UIColor { resolve(.tertiarySystemBackground) }
    var invisibleCharactersColor: UIColor { resolve(.tertiaryLabel) }
    var pageGuideHairlineColor: UIColor { resolve(.separator) }
    var pageGuideBackgroundColor: UIColor { resolve(.secondarySystemBackground) }
    var markedTextBackgroundColor: UIColor { resolve(.systemFill) }

    /// Each style's color on the editor's background, at least 4.5 to 1 against it in both appearances.
    func textColor(for highlightName: String) -> UIColor? {
        switch HighlightStyle(highlightName: highlightName) {
        case .tag: pair(0x9B2393, 0xFF7AB2)
        case .attribute: pair(0x815F03, 0xE5C07B)
        case .string: pair(0xC41A16, 0xFF8170)
        case .comment: pair(0x5D6C79, 0x9AA5B1)
        case .keyword: pair(0x9B2393, 0xFF7AB2)
        case .property: pair(0x326D74, 0x78C2B3)
        case .constant: pair(0x1C00CF, 0xA7A3FF)
        case .type: pair(0x0B4F79, 0x6BDFFF)
        case .punctuation: resolve(.secondaryLabel)
        case .error: resolve(.systemRed)
        case nil: nil
        }
    }

    func fontTraits(for highlightName: String) -> FontTraits {
        HighlightStyle(highlightName: highlightName) == .comment ? .italic : []
    }

    func shadow(for highlightName: String) -> NSShadow? { nil }

    func highlightedRange(forFoundTextRange foundTextRange: NSRange,
                          ofStyle style: UITextSearchFoundTextStyle) -> HighlightedRange? {
        let color: UIColor = style == .highlighted ? .systemYellow : .systemYellow.withAlphaComponent(0.3)
        return HighlightedRange(range: foundTextRange, color: resolve(color), cornerRadius: 2)
    }
}
#endif
