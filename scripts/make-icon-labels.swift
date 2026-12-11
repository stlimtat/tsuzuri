// Makes the labelled app icons from the App Store icon: AppIcon-Beta (TestFlight builds) and AppIcon-Dev (Debug builds).
// Rerun after changing AppIcon.png: swift scripts/make-icon-labels.swift
import AppKit

let assets = URL(fileURLWithPath: "Apps/iOS/Tsuzuri/Assets.xcassets")
let source = assets.appendingPathComponent("AppIcon.appiconset/AppIcon.png")

guard let base = NSImage(contentsOf: source)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fatalError("Can't read \(source.path); run from the repository root")
}

/// Draws `label` in a band across the bottom of the icon, below the artwork and inside the home screen's rounded mask.
func labelled(_ label: String, band: NSColor) -> Data {
    let side = base.width
    let context = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(base, in: CGRect(x: 0, y: 0, width: side, height: side))

    let height = CGFloat(side) * 0.2
    context.setFillColor(band.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: CGFloat(side), height: height))

    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let text = NSAttributedString(string: label, attributes: [
        .font: NSFont.systemFont(ofSize: height * 0.62, weight: .heavy),
        .foregroundColor: NSColor.white,
        .kern: height * 0.08,
    ])
    let size = text.size()
    text.draw(at: CGPoint(x: (CGFloat(side) - size.width) / 2, y: (height - size.height) / 2))
    NSGraphicsContext.current = nil

    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

let contents = """
{
  "images" : [
    {
      "filename" : "AppIcon.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}

"""

for (name, label, band) in [
    ("AppIcon-Beta", "BETA", NSColor(srgbRed: 0.85, green: 0.27, blue: 0.17, alpha: 1)),
    ("AppIcon-Dev", "DEV", NSColor(srgbRed: 0.13, green: 0.55, blue: 0.40, alpha: 1)),
] {
    let set = assets.appendingPathComponent("\(name).appiconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    try labelled(label, band: band).write(to: set.appendingPathComponent("AppIcon.png"))
    try contents.write(to: set.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
    print("Wrote \(set.path)")
}
