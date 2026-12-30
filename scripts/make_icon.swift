// Draws the app icon from the two SVGs in macos/icon: macos/PaperLens.icns and macos/Assets.car.
// macOS 26 and later put the small pictures of a plain .icns into a gray frame, so the app also carries
// the same pictures as an asset catalogue (needs Xcode's actool; the result is kept in the repository).
// Usage: swift scripts/make_icon.swift [--png <folder>]     (--png also keeps the single pictures)
import AppKit
import SwiftUI

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let args = CommandLine.arguments
let art = root.appendingPathComponent("macos/icon")
guard let large = NSImage(contentsOf: art.appendingPathComponent("PaperLens.svg")),
      let small = NSImage(contentsOf: art.appendingPathComponent("PaperLens-small.svg")) else { fatalError("macos/icon/*.svg not found: run from the repository root") }

/// One picture. The Mac grid leaves a margin of 100/1024; the smallest sizes get one whole pixel or two instead.
func draw(_ px: Int) -> Data {
    let size = CGFloat(px), margin: CGFloat = px <= 16 ? 1 : px <= 32 ? 2 : (size * 100 / 1024).rounded()
    let box = CGRect(x: margin, y: margin, width: size - 2 * margin, height: size - 2 * margin)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    context.imageInterpolation = .high
    NSGraphicsContext.current = context
    let cg = context.cgContext
    let shape = RoundedRectangle(cornerRadius: box.width * 0.2257, style: .continuous).path(in: box).cgPath
    if px >= 64 {
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -size * 0.010), blur: size * 0.022, color: CGColor(gray: 0, alpha: 0.32))
        cg.addPath(shape); cg.setFillColor(CGColor(gray: 0.5, alpha: 1)); cg.fillPath()
        cg.restoreGState()
    }
    cg.saveGState()
    cg.addPath(shape); cg.clip()
    (px <= 64 ? small : large).draw(in: box)
    if px >= 64 {                                             // a hairline of light, so the dark half keeps its edge on a dark Dock
        cg.addPath(shape); cg.setLineWidth(max(1, size * 0.005) * 2); cg.replacePathWithStrokedPath(); cg.clip()
        let light = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [CGColor(gray: 1, alpha: 0.34), CGColor(gray: 1, alpha: 0.10)] as CFArray, locations: [0, 1])!
        cg.drawLinearGradient(light, start: CGPoint(x: 0, y: box.maxY), end: CGPoint(x: 0, y: box.minY), options: [])
    }
    cg.restoreGState()
    return rep.representation(using: .png, properties: [:])!
}

let temp = FileManager.default.temporaryDirectory.appendingPathComponent("PaperLensIcon-\(ProcessInfo.processInfo.processIdentifier)")
let set = temp.appendingPathComponent("PaperLens.iconset"), catalogue = temp.appendingPathComponent("Icon.xcassets")
let entry = catalogue.appendingPathComponent("PaperLens.appiconset"), compiled = temp.appendingPathComponent("out")
for folder in [set, entry, compiled] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

var images: [[String: String]] = []
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png", data = draw(points * scale)
    try data.write(to: set.appendingPathComponent(name))
    try data.write(to: entry.appendingPathComponent(name))
    images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    if let at = args.firstIndex(of: "--png"), at + 1 < args.count { try data.write(to: URL(fileURLWithPath: args[at + 1]).appendingPathComponent(name)) }
}
let info: [String: Any] = ["version": 1, "author": "xcode"]
try JSONSerialization.data(withJSONObject: ["images": images, "info": info]).write(to: entry.appendingPathComponent("Contents.json"))
try JSONSerialization.data(withJSONObject: ["info": info]).write(to: catalogue.appendingPathComponent("Contents.json"))

func run(_ tool: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool); process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    try process.run(); process.waitUntilExit()
    guard process.terminationStatus == 0 else { print("\(arguments[0]) failed"); exit(1) }
}
try run("/usr/bin/iconutil", ["-c", "icns", set.path, "-o", root.appendingPathComponent("macos/PaperLens.icns").path])
try run("/usr/bin/xcrun", ["actool", catalogue.path, "--compile", compiled.path, "--platform", "macosx", "--minimum-deployment-target", "15.0",
                           "--app-icon", "PaperLens", "--output-partial-info-plist", compiled.appendingPathComponent("partial.plist").path])
try Data(contentsOf: compiled.appendingPathComponent("Assets.car")).write(to: root.appendingPathComponent("macos/Assets.car"))
try? FileManager.default.removeItem(at: temp)
print("macos/PaperLens.icns, macos/Assets.car")
