import Foundation

/// The page an SVG picture is shown on. An SVG an `<img>` shows runs no script and loads nothing, and the page around
/// it is allowed nothing but the picture itself, so a picture the SVG draws from another file shows blank.
enum VectorPicturePage {
    static func html(_ svg: Data, mediaType: String) -> String {
        """
        <!doctype html><meta http-equiv="Content-Security-Policy" content="\(policy)">
        <meta name="viewport" content="width=device-width"><style>html,body{margin:0;height:100%}\
        img{width:100%;height:100%;object-fit:contain}</style>
        <img alt="" src="data:\(mediaType);base64,\(svg.base64EncodedString())">
        """
    }

    /// Nothing but inline style and the picture's own data URL.
    static let policy = "default-src 'none'; img-src data:; style-src 'unsafe-inline'"
}
