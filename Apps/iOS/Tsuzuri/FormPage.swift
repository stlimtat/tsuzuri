import SwiftUI

/// A form's page: its sections stacked in a scroll view, no wider than reads well, on the grouped background.
struct FormPage<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) { content }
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
        .labelStyle(FormLabelStyle())
    }
}

/// A group of rows under an optional name. The rows are all there all the time, where a `Form` makes and drops them as
/// they scroll, so a text field keeps its state and assistive technologies can reach every row at any text size.
struct FormSection<Content: View>: View {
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

/// Labels without their icons at the accessibility text sizes, where text wrapping around an icon is cut off.
struct FormLabelStyle: LabelStyle {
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

/// Covers what scrolls under the navigation bar, so its text never shows through the bar's buttons.
private struct HardTopEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) { content.scrollEdgeEffectStyle(.hard, for: .top) } else { content }
    }
}

struct FieldLabel: View {
    let label: LocalizedStringKey
    init(_ label: LocalizedStringKey) { self.label = label }

    var body: some View {
        Text(label).font(.subheadline.weight(.semibold))
    }
}

struct ProblemLabel: View {
    let text: Text

    var body: some View {
        Label { text } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            .font(.subheadline)
    }
}

extension Binding<String> {
    /// The text on one line: a Return, or text pasted over several lines, joins it with spaces and then calls `onReturn`.
    /// A wrapping field bound to it shows a long text whole yet stays a single line.
    func singleLine(onReturn: @escaping () -> Void) -> Binding<String> {
        Binding { wrappedValue } set: { new in
            guard new.contains(where: \.isNewline) else { return wrappedValue = new }
            wrappedValue = new.split(whereSeparator: \.isNewline).joined(separator: " ")
            onReturn()
        }
    }
}
