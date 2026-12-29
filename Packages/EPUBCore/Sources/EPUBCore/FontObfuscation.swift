import CryptoKit
import Foundation

/// The font-obfuscation schemes, by algorithm identifier: they mangle a font so it can't be lifted out, and any reader
/// can undo them, so a book that uses only them is not DRM-protected. Both XOR the start of the font with a repeated
/// key derived from the package's identifiers.
enum FontObfuscation: String, Sendable {
    case idpf = "http://www.idpf.org/2008/embedding"
    case adobe = "http://ns.adobe.com/pdf/enc#RC"

    private var obfuscatedLength: Int {
        switch self {
        case .idpf: 1040
        case .adobe: 1024
        }
    }

    /// The key a reader of `package` derives: for IDPF the SHA-1 of the unique identifier without its white space, for
    /// Adobe the bytes of the UUID it holds, else those of the package's first UUID. Nil when there is none.
    func key(for package: PackageDocument) -> [UInt8]? {
        switch self {
        case .idpf:
            guard let identifier = package.uniqueIdentifier else { return nil }
            let space: Set<Unicode.Scalar> = [" ", "\t", "\r", "\n"]
            let text = String(String.UnicodeScalarView(identifier.unicodeScalars.filter { !space.contains($0) }))
            return Array(Insecure.SHA1.hash(data: Data(text.utf8)))
        case .adobe:
            let identifiers = package.metadata.identifiers.map(\.value)
            return ([package.uniqueIdentifier].compactMap { $0 } + identifiers).lazy.compactMap(Self.uuid).first
        }
    }

    private static func uuid(_ identifier: String) -> [UInt8]? {
        let hex = identifier.replacing(/^urn:uuid:/.ignoresCase(), with: "").replacing("-", with: "")
        guard hex.wholeMatch(of: /[0-9A-Fa-f]{32}/) != nil else { return nil }
        let digits = hex.compactMap { $0.hexDigitValue.map(UInt8.init) }
        return stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] }
    }

    /// What turns a font obfuscated with `old` into the same font obfuscated with `new`, or nil when they are the same.
    func rekeying(from old: [UInt8], to new: [UInt8]) -> FontRekeying? {
        old == new ? nil : FontRekeying(mask: zip(old, new).map(^), length: obfuscatedLength)
    }
}

/// Undoes one key and applies another in one pass: `mask` is the two XORed together.
struct FontRekeying: Equatable, Sendable {
    let mask: [UInt8]
    let length: Int

    func callAsFunction(_ font: Data) -> Data {
        var bytes = font
        bytes.withUnsafeMutableBytes { apply(to: $0, at: 0) }
        return bytes
    }

    /// Rekeys a piece of a font in place, given where in the font the piece starts.
    func apply(to piece: UnsafeMutableRawBufferPointer, at offset: Int) {
        guard offset < length else { return }
        for index in 0..<min(length - offset, piece.count) { piece[index] ^= mask[(offset + index) % mask.count] }
    }
}
