import Archive

public enum EPUBError: Error, Equatable, Sendable {
    /// The file is not a safe, readable ZIP archive: damaged, an unsafe entry path, a zip bomb, too many entries.
    /// Saving reports a failed write here too.
    case archive(ArchiveError)
    /// `META-INF/rights.xml` exists, or `META-INF/encryption.xml` encrypts more than fonts obfuscated with the IDPF
    /// or Adobe algorithm.
    case drmProtected
    case missingContainer
    /// `META-INF/container.xml` names no package document, or names one the archive lacks.
    case missingPackage
    /// An XML file the EPUB needs (container, package document, encryption) could not be read safely: it is not
    /// well-formed, is too large, is not UTF-8 or another ASCII-compatible encoding, or declares a DTD subset.
    case malformedXML(path: String)
    /// The package document is well-formed but is not an OPF package, or is too broken to edit, such as elements that
    /// share an id. The message is for logs, not for branching.
    case invalidPackage(String)
    /// The package declares a version other than 2.x or 3.x.
    case unsupportedVersion(String)
    /// Saving would replace the file the document was opened from.
    case destinationIsSource
    /// New metadata leaves out the identifier the package names as its unique identifier, which every EPUB needs.
    case uniqueIdentifierRemoved
    /// New metadata leaves a book whose fonts use Adobe's obfuscation without a UUID identifier, which their key is
    /// derived from, so no reader could show those fonts again.
    case obfuscatedFontsNeedUUID
    /// A new cover names no image in the manifest and the archive, or is empty image data or data of a media type EPUB
    /// does not allow for images (JPEG, PNG, GIF, WebP and SVG).
    case invalidCover
    /// Only the package document and files its manifest lists can be replaced: never `mimetype` or a file under
    /// `META-INF/`.
    case entryNotEditable(String)
    /// The package document doesn't read as a package, so nothing that rewrites it can run. The position is the
    /// package's save problem.
    case packageMalformed(line: Int, column: Int)
    /// Saving would write a book reading systems reject. Nothing was written.
    case saveBlocked([SaveProblem])
    /// A file operation named an item the reading order doesn't hold, by manifest id.
    case notInSpine(String)
    /// A move named a position past the end of the reading order.
    case spinePositionOutOfRange(Int)
    /// A rename gave a name OCF doesn't allow, or one another file in the same directory has.
    case invalidFileName(FileNameProblem)
    /// Deleting would leave the reading order empty.
    case lastSpineItem
    /// The nav document holds the table of contents, so it can't be deleted.
    case navigationDocument
}

/// Why a file can't have the name a rename gave it.
public enum FileNameProblem: Error, Equatable, Sendable {
    /// Nothing before the extension.
    case empty
    /// Longer than 255 bytes in UTF-8, with its extension.
    case tooLong
    /// The name ends in `.`, before the extension.
    case endsWithDot
    /// A character OCF disallows in file names.
    case disallowedCharacter(Character)
    /// Another file in the same directory has the same name after Unicode normalisation and case folding.
    case taken
}
