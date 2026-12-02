import Foundation

/// The OCF container's DRM signals: a rights file, or encryption beyond font obfuscation.
enum DRM {
    static let rightsPath = "META-INF/rights.xml"
    static let encryptionPath = "META-INF/encryption.xml"

    /// The obfuscated fonts that `encryption` lists, by archive path. Anything else it encrypts is DRM.
    static func obfuscatedFonts(encryption: Data, manifest: [ManifestItem]) throws(EPUBError) -> [String: FontObfuscation] {
        let root = try XML.parse(encryption, path: encryptionPath).root
        let encryptedData = root.descendants.filter { $0.name == "EncryptedData" }
        var fonts: [String: FontObfuscation] = [:]
        for entry in encryptedData {
            let algorithm = entry.descendants.first { $0.name == "EncryptionMethod" }?.attribute("Algorithm")
            let target = entry.descendants.first { $0.name == "CipherReference" }?.attribute("URI")
                .flatMap { resolve($0, from: "") }
            guard let obfuscation = algorithm.flatMap(FontObfuscation.init(rawValue:)), let target, isFont(target, manifest)
            else { throw .drmProtected }
            fonts[target] = obfuscation
        }
        return fonts
    }

    private static func isFont(_ path: String, _ manifest: [ManifestItem]) -> Bool {
        if let item = manifest.first(where: { $0.path == path }) {
            return item.mediaType.contains("font") || item.mediaType == "application/vnd.ms-opentype"
        }
        return ["otf", "ttf", "woff", "woff2"].contains((path as NSString).pathExtension.lowercased())
    }
}
