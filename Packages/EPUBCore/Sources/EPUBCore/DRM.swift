import Foundation

/// The OCF container's DRM signals: a rights file, or encryption beyond font obfuscation.
enum DRM {
    static let rightsPath = "META-INF/rights.xml"
    static let encryptionPath = "META-INF/encryption.xml"

    /// The IDPF and Adobe font-obfuscation algorithms: they mangle a font so it can't be lifted out, and any reader
    /// can undo them, so a book that uses only them is not DRM-protected.
    static let fontObfuscation: Set = ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"]

    static func check(encryption: Data, manifest: [ManifestItem]) throws(EPUBError) {
        let root = try XML.parse(encryption, path: encryptionPath).root
        let encryptedData = root.descendants.filter { $0.name == "EncryptedData" }
        for entry in encryptedData {
            let algorithm = entry.descendants.first { $0.name == "EncryptionMethod" }?.attribute("Algorithm")
            let target = entry.descendants.first { $0.name == "CipherReference" }?.attribute("URI")
                .flatMap { resolve($0, from: "") }
            guard let algorithm, fontObfuscation.contains(algorithm), let target, isFont(target, manifest) else {
                throw .drmProtected
            }
        }
    }

    private static func isFont(_ path: String, _ manifest: [ManifestItem]) -> Bool {
        if let item = manifest.first(where: { $0.path == path }) {
            return item.mediaType.contains("font") || item.mediaType == "application/vnd.ms-opentype"
        }
        return ["otf", "ttf", "woff", "woff2"].contains((path as NSString).pathExtension.lowercased())
    }
}
