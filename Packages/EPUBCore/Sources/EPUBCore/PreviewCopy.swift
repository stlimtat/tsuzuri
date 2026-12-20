import Foundation

/// The copy of a content document a preview shows: each element's start tag carries the line it begins on, so the
/// preview can scroll to the element at the editor's cursor. The copy is made from the file's bytes and never saved.
public enum PreviewCopy {
    /// The attribute each element of the copy carries, with the 1-based line its `<` is on.
    public static let lineAttribute = "data-tsuzuri-line"

    public enum Outcome: Sendable, Equatable {
        case numbered(Data)
        case notWellFormed(SaveProblem)
    }

    /// `data` with `lineAttribute` on every start tag, in the file's own encoding, every other byte as written. A start
    /// tag that already has the attribute gets the copy's value in its place. Markup that isn't well-formed gives the
    /// first problem libxml2 finds in it instead, as Save reports it.
    public static func lineNumbered(_ data: Data, at path: String) -> Outcome {
        if let problem = SaveProblem(notWellFormed: data, at: path) { return .notWellFormed(problem) }
        let reader = StartTagReader(data)
        var replacements: [(range: Range<Int>, ascii: String)] = []
        var line = 1, counted = 0
        for tag in reader.tags {
            for unit in reader.units[counted..<tag.range.lowerBound] where unit == 0x0A { line += 1 }
            counted = tag.range.lowerBound
            let numbered = "\(lineAttribute)=\"\(line)\""
            if let written = tag.attributes.first(where: { $0.name == lineAttribute }) {
                replacements.append((written.range, numbered))
            } else {
                // Well-formed, so the tag ends with `>` or `/>`.
                var end = tag.range.upperBound - 1
                if reader.units[end - 1] == 0x2F { end -= 1 }
                replacements.append((end..<end, " " + numbered))
            }
        }
        return .numbered(reader.replacing(replacements))
    }
}

extension EPUBDocument {
    /// The reading-order files with a link that resolves to `path`, in reading order, read from the working copy:
    /// the pages that use a stylesheet.
    public func readingOrderFiles(linkingTo path: String) -> [String] {
        spine.items.compactMap(\.item.path).filter { file($0, linksTo: path) }
    }

    /// The working copy's file at `holder` has a link that resolves to `path`.
    public func file(_ holder: String, linksTo path: String) -> Bool {
        guard let bytes = try? currentBytes(of: holder) else { return false }
        let (base, target) = (parentDirectory(holder), path.precomposedStringWithCanonicalMapping)
        return StartTagReader(bytes).tags.flatMap(\.attributes).contains {
            Self.linkAttributes.contains($0.name) && resolve($0.value, from: base) == target
        }
    }
}
